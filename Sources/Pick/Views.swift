import AppKit
import PickCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject private var session = Session.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var organizing = false
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            // Full screen (F): no top bar; the photo, bubble, filmstrip and info stay.
            if !session.fullScreen {
                TopBar(organizing: $organizing)
                Hairline()
            }
            if session.folder == nil {
                WelcomeView(dropTargeted: dropTargeted)
            } else {
                ZStack {
                    // Switching between the photo and the gallery is the one animated change
                    // (Session.setGallery): a short cross-fade with a slight zoom.
                    if session.gallery {
                        ZStack(alignment: .topLeading) {
                            WallRepresentable()
                            // Same place as the single view's counter.
                            if let r = session.wallRange {
                                CounterBubble(text: "\(r.lowerBound + 1)-\(r.upperBound + 1)")
                                    .padding(12)
                                    .allowsHitTesting(false)
                            }
                        }
                        .background(Color.page)
                        .transition(.opacity.combined(with: .scale(scale: 1.025)))
                    } else {
                        ZStack {
                            CanvasRepresentable()
                            Overlay()
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.975)))
                    }
                    if session.visible.isEmpty && !session.isLoading {
                        Text(session.shots.isEmpty ? "No photos in this folder" : "No photos match \(session.filter.title)")
                            .font(.system(size: TypeScale.body)).foregroundStyle(Color.quiet)
                    }
                }
                if settings.showFilmstrip && !session.gallery {
                    VStack(spacing: 0) {
                        Hairline()
                        FilmstripRepresentable().frame(height: settings.filmstripHeight)
                    }
                    .background(Color.page)
                    // Drag the top edge to make it taller or shorter.
                    .overlay(alignment: .top) { FilmstripResizeHandle() }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .background(Color.window)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowHook { WindowChrome.configure($0) })
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.4), lineWidth: 2).padding(4).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { Session.shared.open(url) } }
            }
            return true
        }
        .sheet(isPresented: $organizing) { OrganizeSheet(isPresented: $organizing) }
        .sheet(item: $session.cardChoice) { CardSheet(layout: $0) }
        .alert("Pick", isPresented: Binding(get: { session.notice != nil }, set: { if !$0 { session.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(session.notice ?? "") }
    }
}

// MARK: Top bar

/// 40 pt bar in place of the title bar: open and card buttons after the traffic lights, the folder
/// (and, in the gallery, the photo) in the middle, the view and batch tools on the right.
struct TopBar: View {
    @Binding var organizing: Bool
    @ObservedObject private var session = Session.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var stats = StatsModel.shared

    var body: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "folder", label: "Open Folder… (⌘O)") { Intake.chooseFolder() }
            // Memory cards inserted now: one click opens (or offers the folders of) a card.
            if !session.cards.isEmpty && session.folder != nil {
                IconMenu(symbol: "sdcard", label: "Open a Memory Card") {
                    ForEach(session.cards, id: \.self) { c in
                        Button { session.open(c) } label: { Label(c.lastPathComponent, systemImage: "sdcard") }
                    }
                }
            }
            DragArea().frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { title.allowsHitTesting(false) }
            tools
        }
        .padding(.leading, session.fullScreen ? WindowChrome.fullScreenInset : WindowChrome.lightsWidth)
        .padding(.trailing, 10)
        .frame(height: WindowChrome.barHeight)
        .background(Color.window)
    }

    private var title: some View {
        HStack(spacing: 8) {
            if let f = session.folder {
                Text(f.lastPathComponent).font(.system(size: TypeScale.body, weight: .medium)).tone(.strong)
                if session.gallery, let c = session.current {
                    Text(c.title).font(.system(size: TypeScale.body)).tone(.quiet).truncationMode(.middle)
                }
            }
            if session.isLoading {
                Spinner()
                Text("Reading…").font(.system(size: TypeScale.body)).tone(.quiet)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 8)
    }

    @ViewBuilder private var tools: some View {
        IconMenu(symbol: session.filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill",
                 active: session.filter != .all,
                 label: session.filter == .all ? "Filter" : "Filter: \(session.filter.title)") {
            Picker("Show", selection: $session.filter) {
                Text("All Photos").tag(ShotFilter.all)
                Text("Picks").tag(ShotFilter.picks)
                Text("Rejects").tag(ShotFilter.rejects)
                Text("Unflagged").tag(ShotFilter.unflagged)
                Divider()
                ForEach(1...5, id: \.self) { n in Text(ShotFilter.minRating(n).title).tag(ShotFilter.minRating(n)) }
                Divider()
                ForEach(ColorLabel.allCases.dropFirst(), id: \.self) { l in Text(ShotFilter.label(l).title).tag(ShotFilter.label(l)) }
            }
            .pickerStyle(.inline)
        }
        .disabled(session.folder == nil)

        if session.gallery {
            IconButton(symbol: "minus.magnifyingglass", label: "Smaller Thumbnails (⌘−)") { Grid.zoomOut() }
                .disabled(settings.gridSize <= 0)
            IconButton(symbol: "plus.magnifyingglass", label: "Larger Thumbnails (⌘+)") { Grid.zoomIn() }
                .disabled(settings.gridSize >= WallView.sizes.count - 1)
        }

        IconButton(symbol: settings.showFilmstrip ? "rectangle.bottomthird.inset.filled" : "rectangle",
                   label: settings.showFilmstrip ? "Hide Filmstrip" : "Show Filmstrip") { Strip.toggle() }
            .disabled(session.gallery || session.folder == nil)

        // Shoot statistics: lenses, bodies, settings and a small timeline.
        IconButton(symbol: stats.isShown ? "info.circle.fill" : "info.circle", active: stats.isShown, label: "Statistics (⌘I)") {
            stats.isShown.toggle()
        }
        .disabled(session.shots.isEmpty)
        .popover(isPresented: $stats.isShown, arrowEdge: .bottom) { StatsView() }

        IconButton(symbol: session.gallery ? "square.grid.3x3.fill" : "square.grid.3x3", active: session.gallery,
                   label: session.gallery ? "Single Photo (⌘G)" : "Gallery (⌘G)") { session.setGallery(!session.gallery) }
            .disabled(session.folder == nil)

        IconButton(symbol: "tray.and.arrow.down", label: "Organize Picks and Rejects…") { organizing = true }
            .disabled(session.shots.isEmpty)
    }
}

// MARK: Welcome

struct WelcomeView: View {
    var dropTargeted = false
    @ObservedObject private var session = Session.shared
    private var cards: [URL] { session.cards }

    var body: some View {
        VStack(spacing: 16) {
            // Empty state: a light well with a 1 pt edge, an SF Symbol (never the app icon).
            Button { Intake.chooseFolder() } label: {
                VStack(spacing: 12) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 34, weight: .light))
                        .foregroundStyle(dropTargeted ? Color.strong : Color.soft)
                    Text("Drop a folder or a memory card here").font(.system(size: TypeScale.body)).foregroundStyle(Color.quiet)
                }
                .frame(width: 380, height: 200)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(dropTargeted ? 0.06 : 0.03)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(dropTargeted ? Color.lineStrong : Color.line, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open Folder… (⌘O)")
            if !cards.isEmpty {
                VStack(spacing: 6) {
                    ForEach(cards, id: \.self) { card in
                        Button { Session.shared.open(card) } label: { CardLabel(card: card) }
                            .buttonStyle(.secondary)
                            .help("Open \(card.path)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.page)
    }
}

// MARK: Memory cards

/// "Untitled - Sony · 2 folders · 340 photos", read from the card's layout in the background.
struct CardLabel: View {
    let card: URL
    @State private var layout: CardLayout?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sdcard")
            Text(card.lastPathComponent)
            if let l = layout {
                Text(CardLabel.summary(l)).foregroundStyle(Color.soft).monospacedDigit()
            }
        }
        .task(id: card) {
            let url = card
            layout = await Task.detached(priority: .userInitiated) { CardLayout.read(url) }.value
        }
    }

    static func summary(_ l: CardLayout) -> String {
        var parts: [String] = []
        if let b = l.brand { parts.append(b) }
        if l.folders.count > 1 { parts.append("\(l.folders.count) folders") }
        parts.append("\(l.total) photo\(l.total == 1 ? "" : "s")")
        return parts.joined(separator: " · ")
    }
}

/// A card with several photo folders: choose one, or every photo on the card.
struct CardSheet: View {
    let layout: CardLayout
    @ObservedObject private var session = Session.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(layout.name).font(.system(size: TypeScale.title, weight: .semibold)).foregroundStyle(Color.strong)
            Text("This card has \(layout.folders.count) photo folders. Choose one, or open every photo on the card.")
                .font(.system(size: TypeScale.body)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 2) {
                CardRow(title: "All Photos", detail: CardLabel.summary(layout), sample: layout.folders.first?.sample, symbol: "square.stack") {
                    session.openCardFolder(layout.dcim)
                }
                Hairline().padding(.vertical, 4)
                ForEach(layout.folders) { f in
                    CardRow(title: f.name, detail: CardSheet.detail(f), sample: f.sample, symbol: nil) {
                        session.openCardFolder(f.url)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { session.cardChoice = nil }.keyboardShortcut(.cancelAction).buttonStyle(.secondary)
            }
        }
        .padding(Layout.gutter)
        .frame(width: 480)
        .modalPanel()
    }

    static func detail(_ f: CardFolder) -> String {
        var parts: [String] = []
        if let b = f.brand { parts.append(b) }
        parts.append("\(f.count) photo\(f.count == 1 ? "" : "s")")
        if let a = f.first, let b = f.last {
            let s1 = a.formatted(date: .abbreviated, time: .omitted), s2 = b.formatted(date: .abbreviated, time: .omitted)
            parts.append(s1 == s2 ? s1 : "\(s1) - \(s2)")
        }
        return parts.joined(separator: " · ")
    }
}

struct CardRow: View {
    let title: String
    let detail: String
    let sample: URL?
    let symbol: String?
    let action: () -> Void
    @State private var thumb: CGImage?
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    Rectangle().fill(Color.well)
                    if let thumb { Image(decorative: thumb, scale: 2).resizable().aspectRatio(contentMode: .fill) }
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.strong)
                            .frame(width: 26, height: 26).background(Circle().fill(Color(white: 0.09).opacity(0.9)))
                    }
                }
                .frame(width: 66, height: 44).clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: TypeScale.body, weight: .medium)).foregroundStyle(Color.strong)
                    Text(detail).font(.system(size: TypeScale.small)).foregroundStyle(Color.soft).monospacedDigit()
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.quiet)
            }
            .padding(6)
            .contentShape(Rectangle())
            .background(Rectangle().fill(Color.white.opacity(hover ? 0.04 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
        .task(id: sample) {
            guard let url = sample else { return }
            thumb = await Task.detached(priority: .userInitiated) { PreviewEngine.thumbnail(url, maxPixel: 160) }.value
        }
    }
}

// MARK: Overlay

/// Over the photo: the counter (and zoom) top left, the tags bottom left, the info panel with the
/// histogram bottom right.
struct Overlay: View {
    @ObservedObject private var session = Session.shared

    var body: some View {
        VStack {
            HStack(spacing: 8) {
                PhotoCounter()
                if let z = session.zoom {
                    Text("\(Int((z * 100).rounded()))%").monospacedDigit()
                        .font(.system(size: TypeScale.small, weight: .semibold)).foregroundStyle(Color.strong)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .viewerCapsule()
                }
                Spacer()
            }
            Spacer()
            HStack(alignment: .bottom) {
                TagChip(tags: session.currentTags)
                Spacer()
                if let shot = session.current { InfoPanel(shot: shot) }
            }
        }
        .padding(12)
        .allowsHitTesting(false)
    }
}

struct TagChip: View {
    let tags: Tags

    var body: some View {
        if !tags.isEmpty {
            HStack(spacing: 8) {
                switch tags.flag {
                case .pick: Image(systemName: "flag.fill").foregroundStyle(Color.strong)
                case .reject: Image(systemName: "xmark.circle.fill").foregroundStyle(Color.danger)
                case .none: EmptyView()
                }
                if tags.rating > 0 {
                    HStack(spacing: 1) {
                        ForEach(0..<5, id: \.self) { i in
                            Image(systemName: "star.fill").font(.system(size: 11))
                                .foregroundStyle(i < tags.rating ? Color.strong : Color.white.opacity(0.18))
                        }
                    }
                }
                if let c = labelColor(tags.label) {
                    Circle().fill(Color(nsColor: c)).frame(width: 6, height: 6)
                }
            }
            .font(.system(size: TypeScale.small, weight: .semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .viewerCapsule()
        }
    }
}

/// Position of the photo on screen / number of photos shown, always on screen.
struct PhotoCounter: View {
    @ObservedObject private var session = Session.shared

    var body: some View {
        if !session.visible.isEmpty {
            CounterBubble(text: "\(session.position + 1) / \(session.visible.count)")
        }
    }
}

/// Floating capsule for a counter. When the text changes the digits roll and the capsule eases
/// to its new width, instead of jumping.
struct CounterBubble: View {
    let text: String

    var body: some View {
        Text(text).monospacedDigit()
            .font(.system(size: TypeScale.small, weight: .semibold))
            .foregroundStyle(Color.strong)
            .contentTransition(.numericText())
            .padding(.horizontal, 9).padding(.vertical, 4)
            .viewerCapsule()
            .animation(Motion.standard, value: text)
    }
}

/// Photo info and histogram, always shown, in a floating dark panel.
struct InfoPanel: View {
    let shot: Shot
    @ObservedObject private var session = Session.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(shot.title).font(.system(size: TypeScale.panel, weight: .semibold)).foregroundStyle(Color.strong)
                .lineLimit(1).truncationMode(.middle)
            if let i = session.info {
                let line = [i.focalText, i.apertureText, i.exposureText, i.isoText].compactMap { $0 }.joined(separator: "   ")
                if !line.isEmpty {
                    Text(line).font(.system(size: TypeScale.small, weight: .medium)).monospacedDigit().foregroundStyle(Color.strong)
                }
                let gear = [i.camera, i.lens].compactMap { $0 }.joined(separator: " · ")
                if !gear.isEmpty { Text(gear).font(.system(size: TypeScale.small)).foregroundStyle(Color.soft).lineLimit(1) }
            }
            if let h = session.histogram {
                HistogramView(histogram: h, mode: settings.histogram).frame(width: 220, height: 64).padding(.top, 2)
            }
        }
        .frame(width: 220, alignment: .leading)
        .padding(Layout.inset)
        .floatingPanel()
    }
}

/// Compact histogram, drawn from the counts of the picture on screen. Square-root scale so
/// shadows and highlights stay visible next to a tall peak.
struct HistogramView: View {
    let histogram: Histogram
    let mode: HistogramMode

    var body: some View {
        Canvas { ctx, size in
            func path(_ bins: [UInt32], _ peak: Double) -> Path {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height))
                for i in 0..<256 {
                    let x = CGFloat(i) / 255 * size.width
                    let y = size.height - CGFloat((Double(bins[i]).squareRoot() / peak)) * size.height
                    p.addLine(to: CGPoint(x: x, y: max(0, y)))
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.closeSubpath()
                return p
            }
            // Quarter lines, barely there.
            for q in 1...3 {
                let x = (size.width * CGFloat(q) / 4).rounded() + 0.5
                ctx.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.06)))
            }
            switch mode {
            case .luminance:
                let peak = max(1, Double(histogram.l.dropFirst().dropLast().max() ?? 1).squareRoot())
                ctx.fill(path(histogram.l, peak), with: .color(.white.opacity(0.7)))
            case .rgb:
                let peak = max(1, [histogram.r, histogram.g, histogram.b].map { Double($0.dropFirst().dropLast().max() ?? 1).squareRoot() }.max() ?? 1)
                ctx.blendMode = .plusLighter
                // Contained channels: where all three overlap the sum is a soft grey, not a white block.
                ctx.fill(path(histogram.r, peak), with: .color(Color(red: 0.95, green: 0.38, blue: 0.36).opacity(0.5)))
                ctx.fill(path(histogram.g, peak), with: .color(Color(red: 0.40, green: 0.85, blue: 0.48).opacity(0.5)))
                ctx.fill(path(histogram.b, peak), with: .color(Color(red: 0.40, green: 0.55, blue: 0.98).opacity(0.5)))
            }
        }
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.28)))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.line, lineWidth: 1))
    }
}

// MARK: Filmstrip

@MainActor
enum Strip {
    /// Shows or hides the filmstrip, sliding it in or out.
    static func toggle() {
        withAnimation(Motion.standard) { AppSettings.shared.showFilmstrip.toggle() }
    }
}

/// Invisible band over the filmstrip's top edge: drag it up or down to resize the strip, between
/// 50 % and 150 % of its default height. The pointer turns into the up-down resize arrow.
struct FilmstripResizeHandle: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var start: Double?
    @State private var hovering = false

    var body: some View {
        Color.clear
            .frame(height: 8)
            .contentShape(Rectangle())
            .offset(y: -4)
            .onHover { inside in
                if inside, !hovering { NSCursor.resizeUpDown.push() } else if !inside, hovering { NSCursor.pop() }
                hovering = inside
            }
            .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { g in
                        let base = start ?? settings.filmstripHeight
                        if start == nil { start = base }
                        let h = base - g.translation.height
                        var t = Transaction(); t.disablesAnimations = true
                        withTransaction(t) {
                            settings.filmstripHeight = Double(min(FilmstripView.maxHeight, max(FilmstripView.minHeight, h))).rounded()
                        }
                    }
                    .onEnded { _ in start = nil }
            )
    }
}

// MARK: Gallery zoom

@MainActor
enum Grid {
    static func zoomIn() { let s = AppSettings.shared; s.gridSize = min(WallView.sizes.count - 1, s.gridSize + 1) }
    static func zoomOut() { let s = AppSettings.shared; s.gridSize = max(0, s.gridSize - 1) }
}

// MARK: Organize

struct OrganizeSheet: View {
    @Binding var isPresented: Bool
    @ObservedObject private var session = Session.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var action: Organizer.Action = .copy
    @State private var root: URL?
    @State private var running = false
    /// Capture date and camera of the first photo, read once (not on every redraw).
    @State private var sample: (date: Date, camera: String?)?

    private var list: [Shot] { session.shots(for: action) }
    private var destination: URL? { root ?? session.folder }

    var body: some View {
        let list = self.list
        VStack(alignment: .leading, spacing: 16) {
            Text("Organize").font(.system(size: TypeScale.title, weight: .semibold)).foregroundStyle(Color.strong)
            MatteSegmented(selection: $action, options: [(.copy, "Copy Picks"), (.move, "Move Picks"), (.trash, "Move Rejects to Trash")])

            if action != .trash {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("Destination").frame(width: 90, alignment: .leading).foregroundStyle(Color.soft)
                        Text(destination?.path ?? "-").lineLimit(1).truncationMode(.head).foregroundStyle(Color.strong)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        IconButton(symbol: "folder", size: 26, symbolSize: 12, label: "Choose Destination…") { chooseRoot() }
                    }
                    HStack(spacing: 8) {
                        Text("Subfolder").frame(width: 90, alignment: .leading).foregroundStyle(Color.soft)
                        MatteField(placeholder: "Picks/{date}", text: $settings.organizeTemplate)
                    }
                    Text("Tokens: {date} {year} {month} {day} {folder} {camera}. Slashes make subfolders.")
                        .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet)
                    if let first = list.first, let d = destination, let s = sample {
                        let sub = Organizer.folder(template: settings.organizeTemplate, date: s.date,
                                                   sourceFolder: first.files[0].deletingLastPathComponent(), camera: s.camera)
                        Text("Example: \(d.appendingPathComponent(sub).appendingPathComponent(first.files[0].lastPathComponent).path)")
                            .font(.system(size: TypeScale.small)).foregroundStyle(Color.quiet).lineLimit(2).truncationMode(.head)
                    }
                }
                .font(.system(size: TypeScale.body))
            } else {
                Text("Rejected photos, with their paired files and sidecars, go to the Trash. Undo (⌘Z) puts them back.")
                    .font(.system(size: TypeScale.body)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            }

            let files = list.reduce(0) { $0 + Organizer.files(of: $1).count }
            Text(list.isEmpty ? "No photos to process." : "\(list.count) photo\(list.count == 1 ? "" : "s") (\(files) files)")
                .font(.system(size: TypeScale.body, weight: .medium)).monospacedDigit().foregroundStyle(Color.strong)

            HStack(spacing: 8) {
                if running { Spinner() }
                Spacer()
                Button("Cancel") { isPresented = false }.keyboardShortcut(.cancelAction).buttonStyle(.secondary)
                Button(action == .copy ? "Copy" : action == .move ? "Move" : "Move to Trash") { run() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primary)
                    .disabled(list.isEmpty || running || (action != .trash && destination == nil))
            }
        }
        .padding(Layout.gutter)
        .frame(width: 520)
        .modalPanel()
        .task(id: list.first?.id) {
            guard let url = list.first?.display else { sample = nil; return }
            sample = await Task.detached(priority: .userInitiated) {
                let info = Metadata.info(url)
                return (info.date ?? Metadata.captureDate(url), info.camera)
            }.value
        }
    }

    private func chooseRoot() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = destination
        p.prompt = "Choose"
        if p.runModal() == .OK { root = p.url }
    }

    private func run() {
        guard let d = destination else { return }
        running = true
        session.organize(action, root: d, template: settings.organizeTemplate) { _ in
            running = false
            isPresented = false
        }
    }
}

// MARK: Intake

@MainActor
enum Intake {
    static func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.allowsMultipleSelection = false
        p.prompt = "Open"
        p.message = "Choose a folder of photos or a memory card"
        if p.runModal() == .OK, let u = p.url { Session.shared.open(u) }
    }
}

extension CardLayout: Identifiable {
    public var id: URL { root }
}
