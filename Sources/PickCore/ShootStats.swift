import Foundation
import ImageIO

/// Shooting statistics of a set of shots: lenses, bodies, focal lengths, exposure settings and
/// when the photos were taken. Read from the file headers only (no image is decoded).
public enum ShootStats {
    public struct Bar: Identifiable, Sendable, Equatable {
        public var id: String { label }
        public let label: String
        public let count: Int
    }

    /// Photos per time step, for the small histogram.
    public struct Bin: Identifiable, Sendable, Equatable {
        public var id: Date { start }
        public let start: Date
        public let end: Date
        public let count: Int
        /// Index (into the shots given) of the first photo of the step.
        public let first: Int?
    }

    public struct Report: Sendable, Equatable {
        public var photos = 0
        /// Photos without a capture date (left out of the histogram).
        public var undated = 0
        public var first: Date?
        public var last: Date?
        public var bins: [Bin] = []
        public var step: TimeInterval = 60
        public var lenses: [Bar] = []
        public var bodies: [Bar] = []
        public var focals: [Bar] = []
        public var apertures: [Bar] = []
        public var shutters: [Bar] = []
        public var isos: [Bar] = []
        public init() {}
    }

    /// Reads the shooting data of each shot, several files at once. A RAW + JPG pair is read from
    /// its JPG (same EXIF, a fraction of the cost). `progress` is called on any thread.
    public static func read(_ shots: [Shot], progress: @escaping @Sendable (Int) -> Void) async -> [String: PhotoInfo] {
        let width = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
        return await withTaskGroup(of: (String, PhotoInfo).self) { group in
            var out: [String: PhotoInfo] = [:]
            var next = 0
            func add() {
                guard next < shots.count else { return }
                let s = shots[next]
                next += 1
                group.addTask { (s.id, Metadata.info(s.display)) }
            }
            for _ in 0..<width { add() }
            while let (id, info) = await group.next() {
                out[id] = info
                if out.count % 25 == 0 { progress(out.count) }
                add()
            }
            progress(out.count)
            return out
        }
    }

    public static func report(_ shots: [Shot], info: [String: PhotoInfo]) -> Report {
        var r = Report()
        r.photos = shots.count
        var lenses: [String: Int] = [:], bodies: [String: Int] = [:], focals: [String: Int] = [:]
        var apertures: [Double: Int] = [:], shutters: [Double: Int] = [:], isos: [Int: Int] = [:]
        var dated: [(Date, Int)] = []
        for (k, s) in shots.enumerated() {
            guard let i = info[s.id] else { continue }
            if let d = i.date { dated.append((d, k)) } else { r.undated += 1 }
            lenses[clean(i.lens) ?? "Unknown lens", default: 0] += 1
            bodies[clean(i.camera) ?? "Unknown camera", default: 0] += 1
            if let f = i.focalLength, f > 0 { focals[band(f), default: 0] += 1 }
            if let a = i.aperture, a > 0 { apertures[nearest(a, apertureScale), default: 0] += 1 }
            if let t = i.exposure, t > 0 { shutters[nearest(t, shutterScale), default: 0] += 1 }
            if let iso = i.iso, iso > 0 { isos[iso, default: 0] += 1 }
        }
        func bars<K>(_ d: [K: Int], _ label: (K) -> String) -> [Bar] {
            d.map { Bar(label: label($0.key), count: $0.value) }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        }
        r.lenses = bars(lenses) { $0 }
        r.bodies = bars(bodies) { $0 }
        r.focals = bars(focals) { $0 }
        r.apertures = bars(apertures) { "ƒ/" + number($0) }
        r.shutters = bars(shutters) { shutterLabel($0) }
        r.isos = bars(isos) { "ISO \($0)" }

        dated.sort { $0.0 < $1.0 }
        r.first = dated.first?.0
        r.last = dated.last?.0
        if let f = dated.first?.0, let l = dated.last?.0 {
            // A round step giving about 48 bars over the shoot.
            let span = max(l.timeIntervalSince(f), 60)
            let steps: [TimeInterval] = [10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200, 86400]
            let step = steps.first { span / $0 <= 48 } ?? 86400
            r.step = step
            let t0 = (f.timeIntervalSinceReferenceDate / step).rounded(.down) * step
            let n = Int(((l.timeIntervalSinceReferenceDate - t0) / step).rounded(.down)) + 1
            var counts = [Int](repeating: 0, count: n), firsts = [Int?](repeating: nil, count: n)
            for (d, k) in dated {
                let b = min(n - 1, Int((d.timeIntervalSinceReferenceDate - t0) / step))
                counts[b] += 1
                if firsts[b] == nil { firsts[b] = k }
            }
            r.bins = (0..<n).map {
                Bin(start: Date(timeIntervalSinceReferenceDate: t0 + Double($0) * step),
                    end: Date(timeIntervalSinceReferenceDate: t0 + Double($0 + 1) * step), count: counts[$0], first: firsts[$0])
            }
        }
        return r
    }

    // MARK: Labels

    private static func clean(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s != "----" else { return nil }
        return s
    }

    private static func band(_ f: Double) -> String {
        let bands: [(Double, String)] = [(20, "Under 20 mm"), (28, "20-27 mm"), (35, "28-34 mm"), (50, "35-49 mm"),
                                         (85, "50-84 mm"), (135, "85-134 mm"), (200, "135-199 mm"), (400, "200-399 mm")]
        return bands.first { f < $0.0 - 0.5 }?.1 ?? "400 mm and longer"
    }

    /// Standard third-stop scales: odd values a camera reports (ƒ/7.0, 1/248 s) join their stop.
    static let apertureScale: [Double] = [0.95, 1, 1.1, 1.2, 1.4, 1.6, 1.8, 2, 2.2, 2.5, 2.8, 3.2, 3.5, 4, 4.5, 5, 5.6, 6.3, 7.1, 8,
                                          9, 10, 11, 13, 14, 16, 18, 20, 22, 25, 29, 32, 36, 40, 45, 51, 57, 64]
    static let shutterScale: [Double] = [60, 50, 40, 30, 25, 20, 15, 13, 10, 8, 6, 5, 4, 3.2, 2.5, 2, 1.6, 1.3, 1, 0.8, 0.6, 0.5, 0.4, 0.3]
        + [4, 5, 6, 8, 10, 13, 15, 20, 25, 30, 40, 50, 60, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600,
           2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800, 16000, 20000, 25600, 32000].map { 1 / $0 }

    private static func nearest(_ v: Double, _ scale: [Double]) -> Double {
        scale.min { abs(log($0 / v)) < abs(log($1 / v)) } ?? v
    }

    private static func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    private static func shutterLabel(_ t: Double) -> String {
        t >= 0.3 ? number((t * 10).rounded() / 10) + " s" : "1/\(Int((1 / t).rounded())) s"
    }
}
