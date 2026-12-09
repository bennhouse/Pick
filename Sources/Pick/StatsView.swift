import Charts
import PickCore
import SwiftUI

extension Locale {
    /// Numbers in the suite's English: 2,100, not 2.100.
    static let english = Locale(identifier: "en_US")
}

/// The shoot's statistics (i button, ⌘I): when the photos were taken, lenses, bodies, focal
/// lengths and exposure settings, for the photos the filter shows. The shooting data is read from
/// the file headers the first time, then kept for the folder.
@MainActor
final class StatsModel: ObservableObject {
    static let shared = StatsModel()

    @Published var isShown = false { didSet { if isShown { refresh() } } }
    @Published private(set) var report = ShootStats.Report()
    @Published private(set) var reading: (done: Int, total: Int)?

    private var info: [String: PhotoInfo] = [:]
    private var folder: URL?
    private var token = 0

    /// Recomputes for the photos visible now, reading the ones not read yet.
    func refresh() {
        let s = Session.shared
        if s.folder != folder { folder = s.folder; info = [:] }
        let shots = s.visible
        let missing = shots.filter { info[$0.id] == nil }
        token += 1
        let t = token
        guard !missing.isEmpty else {
            reading = nil
            report = ShootStats.report(shots, info: info)
            return
        }
        reading = (0, missing.count)
        let dir = folder
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) {
                await ShootStats.read(missing) { n in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.token == t else { return }
                            self.reading = (n, missing.count)
                        }
                    }
                }
            }.value
            guard let self, self.token == t, self.folder == dir else { return }
            self.info.merge(read) { a, _ in a }
            self.reading = nil
            self.report = ShootStats.report(Session.shared.visible, info: self.info)
        }
    }
}

struct StatsView: View {
    @ObservedObject private var model = StatsModel.shared
    @ObservedObject private var session = Session.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let r = model.reading {
                VStack(spacing: 10) {
                    MatteProgress(value: Double(r.done) / Double(max(1, r.total))).frame(width: 220)
                    Text("Reading \(r.done.formatted(.number.locale(.english))) of \(r.total.formatted(.number.locale(.english)))…")
                        .font(.system(size: TypeScale.body)).monospacedDigit().tone(.quiet)
                }
                .frame(maxWidth: .infinity, minHeight: 300)
            } else if model.report.photos == 0 {
                Text("No photos").font(.system(size: TypeScale.body)).tone(.quiet).frame(maxWidth: .infinity, minHeight: 300)
            } else {
                TimeHistogram(report: model.report)
                Hairline()
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 28, alignment: .top), GridItem(.flexible(), spacing: 28, alignment: .top)],
                          alignment: .leading, spacing: 20) {
                    StatCard(title: "Lenses", symbol: "camera.aperture", bars: model.report.lenses, total: model.report.photos)
                    StatCard(title: "Bodies", symbol: "camera", bars: model.report.bodies, total: model.report.photos)
                    StatCard(title: "Focal Lengths", symbol: "scope", bars: model.report.focals, total: model.report.photos)
                    StatCard(title: "Apertures", symbol: "circle.dotted", bars: model.report.apertures, total: model.report.photos)
                    StatCard(title: "Shutter Speeds", symbol: "timer", bars: model.report.shutters, total: model.report.photos)
                    StatCard(title: "ISO", symbol: "sun.max", bars: model.report.isos, total: model.report.photos)
                }
            }
        }
        .padding(Layout.gutter)
        .frame(width: 780)
        .background(Color.page)
        .presentationBackground(Color.page)
        // The filter decides which photos count.
        .onChange(of: session.filter) { _, _ in model.refresh() }
        .onChange(of: session.tagsVersion) { _, _ in if session.filter != .all { model.refresh() } }
    }

    private var header: some View {
        let r = model.report
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(r.photos.formatted(.number.locale(.english))) photo\(r.photos == 1 ? "" : "s")")
                .font(.system(size: TypeScale.title, weight: .semibold)).monospacedDigit().tone(.strong)
            if session.filter != .all { Text(session.filter.title).font(.system(size: TypeScale.body)).tone(.soft) }
            Spacer()
            if let f = r.first, let l = r.last {
                Text(Self.range(f, l)).font(.system(size: TypeScale.body)).monospacedDigit().tone(.soft)
            }
        }
    }

    static func range(_ f: Date, _ l: Date) -> String {
        let cal = Calendar.current
        let day = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
        if cal.isDate(f, inSameDayAs: l) { return "\(f.formatted(day)) · \(hhmm(f)) - \(hhmm(l))" }
        return "\(f.formatted(day)) \(hhmm(f)) - \(l.formatted(day)) \(hhmm(l))"
    }

    /// Always two digits each: 09:05, 13:00, 00:00.
    static func hhmm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

/// Photos per round time step. Hover a bar for its time and count; click it to go to its first photo.
struct TimeHistogram: View {
    let report: ShootStats.Report
    @State private var hovered: ShootStats.Bin?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("When", systemImage: "chart.bar.xaxis").font(.system(size: TypeScale.panel, weight: .semibold)).tone(.strong)
                Spacer()
                Group {
                    if let h = hovered { hoverCaption(h) } else { Text(caption) }
                }
                .font(.system(size: TypeScale.small)).monospacedDigit().tone(.quiet)
            }
            Chart(report.bins) { b in bar(b) }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Color.line)
                    AxisValueLabel().font(.system(size: TypeScale.micro)).foregroundStyle(Color.quiet)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                    AxisTick().foregroundStyle(Color.lineStrong)
                    AxisValueLabel(format: multiDay ? .dateTime.day().month(.abbreviated).hour().minute() : .dateTime.hour().minute())
                        .font(.system(size: TypeScale.micro)).foregroundStyle(Color.quiet)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let p): hovered = bin(at: p, proxy, geo)
                            case .ended: hovered = nil
                            }
                        }
                        .onTapGesture { p in
                            if let b = bin(at: p, proxy, geo), let i = b.first { Session.shared.go(to: i) }
                        }
                }
            }
            .frame(height: 110)
        }
    }

    /// A bar from zero, with a small gap before the next one.
    private func bar(_ b: ShootStats.Bin) -> some ChartContent {
        let end = b.end.addingTimeInterval(-report.step * 0.14)
        let lit = hovered == nil || hovered == b
        return RectangleMark(xStart: .value("From", b.start), xEnd: .value("To", end),
                       yStart: .value("Zero", 0), yEnd: .value("Photos", b.count))
            .foregroundStyle(Color.white.opacity(lit ? 0.65 : 0.3))
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 1.5, topTrailingRadius: 1.5))
    }

    private var multiDay: Bool {
        guard let f = report.first, let l = report.last else { return false }
        return !Calendar.current.isDate(f, inSameDayAs: l)
    }

    /// The hovered bar's "09:00 – 09:10 · 12 photos", in blocks that stay put from bar to bar:
    /// times are always HH:mm (tabular digits), the count is right-aligned in room for the
    /// largest count, and "photo"/"photos" left-aligned in room for "photos".
    private func hoverCaption(_ h: ShootStats.Bin) -> some View {
        let widest = report.bins.map(\.count).max() ?? 0
        return HStack(spacing: 0) {
            Text(StatsView.hhmm(h.start))
            Text(" - ")
            Text(StatsView.hhmm(h.end))
            Text(" · ")
            ZStack(alignment: .trailing) {
                Text(widest.formatted(.number.locale(.english))).hidden()
                Text(h.count.formatted(.number.locale(.english)))
            }
            ZStack(alignment: .leading) {
                Text(" photos").hidden()
                Text(h.count == 1 ? " photo" : " photos")
            }
        }
        .fixedSize()
    }

    private var caption: String {
        let s = report.step
        let step = s < 60 ? "\(Int(s)) s" : s < 3600 ? "\(Int(s / 60)) min" : s < 86400 ? "\(Int(s / 3600)) h" : "1 day"
        return "bar = \(step)" + (report.undated > 0 ? " · \(report.undated) undated" : "")
    }

    private func bin(at p: CGPoint, _ proxy: ChartProxy, _ geo: GeometryProxy) -> ShootStats.Bin? {
        guard let frame = proxy.plotFrame.map({ geo[$0] }) else { return nil }
        guard let d: Date = proxy.value(atX: p.x - frame.minX) else { return nil }
        return report.bins.first { d >= $0.start && d < $0.end }
    }
}

/// One subject: its most used values as thin bars, the rest summed up.
struct StatCard: View {
    let title: String
    let symbol: String
    let bars: [ShootStats.Bar]
    let total: Int
    private let rows = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(title, systemImage: symbol).font(.system(size: TypeScale.panel, weight: .semibold)).tone(.strong)
                Spacer()
                if bars.count > 1 { Text("\(bars.count)").font(.system(size: TypeScale.small)).monospacedDigit().tone(.quiet) }
            }
            Hairline()
            if bars.isEmpty {
                Text("No data").font(.system(size: TypeScale.body)).tone(.quiet)
            } else {
                let top = bars.first?.count ?? 1
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(bars.prefix(rows)) { b in
                        HStack(spacing: 8) {
                            Text(b.label).font(.system(size: TypeScale.body)).tone(.strong).lineLimit(1).truncationMode(.middle)
                                .frame(width: 150, alignment: .leading)
                                .help(b.label)
                            GeometryReader { g in
                                Capsule().fill(Color.white.opacity(0.55))
                                    .frame(width: max(3, g.size.width * CGFloat(b.count) / CGFloat(top)), height: 3)
                                    .frame(maxHeight: .infinity, alignment: .center)
                            }
                            .frame(height: 12)
                            Text(b.count.formatted(.number.locale(.english))).font(.system(size: TypeScale.body)).monospacedDigit().tone(.strong)
                                .frame(width: 40, alignment: .trailing)
                            Text("\(Int((Double(b.count) / Double(max(1, total)) * 100).rounded())) %").font(.system(size: TypeScale.body)).monospacedDigit()
                                .tone(.soft).lineLimit(1).fixedSize().frame(width: 46, alignment: .trailing)
                        }
                    }
                    if bars.count > rows {
                        let rest = bars.dropFirst(rows).reduce(0) { $0 + $1.count }
                        Text("\(bars.count - rows) more · \(rest.formatted(.number.locale(.english))) photo\(rest == 1 ? "" : "s")")
                            .font(.system(size: TypeScale.small)).monospacedDigit().tone(.quiet)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
