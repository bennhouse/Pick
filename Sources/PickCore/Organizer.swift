import Foundation

/// Batch actions at the end of a cull: copy or move shots into a destination built from a
/// template, or move them to the Trash. Every file of a shot (RAW, JPG, .xmp sidecar) travels
/// together and keeps the same base name; a name already taken gets "-1", "-2"… for all of them.
public enum Organizer {
    public enum Action: String, CaseIterable, Sendable { case copy, move, trash }

    /// One file operation, kept so the whole batch can be undone.
    public struct Step: Sendable {
        public let from: URL
        public let to: URL
        public let action: Action
    }

    public struct Result: Sendable {
        public var steps: [Step] = []
        public var failures: [(URL, String)] = []
    }

    /// Template tokens: {date} 2026-11-20, {year} 2026, {month} 11, {day} 20, {folder} (name of the
    /// shot's original folder), {camera}. Slashes make subfolders.
    public static func folder(template: String, date: Date, sourceFolder: URL, camera: String?) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        let y = String(format: "%04d", c.year ?? 0), m = String(format: "%02d", c.month ?? 0), d = String(format: "%02d", c.day ?? 0)
        var s = template
        let map = ["{date}": "\(y)-\(m)-\(d)", "{year}": y, "{month}": m, "{day}": d,
                   "{folder}": sourceFolder.lastPathComponent, "{camera}": camera ?? "Unknown Camera"]
        for (k, v) in map { s = s.replacingOccurrences(of: k, with: v.replacingOccurrences(of: "/", with: "-")) }
        return s.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != ".." }.joined(separator: "/")
    }

    /// Files of a shot, with its sidecar when there is one.
    public static func files(of shot: Shot) -> [URL] {
        var f = shot.files
        if FileManager.default.fileExists(atPath: shot.sidecar.path) { f.append(shot.sidecar) }
        // Darktable-style sidecars (IMG_0001.ARW.xmp) travel too.
        for u in shot.files {
            let dt = u.appendingPathExtension("xmp")
            if FileManager.default.fileExists(atPath: dt.path) { f.append(dt) }
        }
        return f
    }

    public static func run(_ shots: [Shot], action: Action, root: URL, template: String,
                           progress: ((Int) -> Void)? = nil) -> Result {
        let fm = FileManager.default
        var result = Result()
        for (n, shot) in shots.enumerated() {
            let files = files(of: shot)
            if action == .trash {
                for f in files {
                    do {
                        var out: NSURL?
                        try fm.trashItem(at: f, resultingItemURL: &out)
                        result.steps.append(Step(from: f, to: (out as URL?) ?? f, action: .trash))
                    } catch { result.failures.append((f, error.localizedDescription)) }
                }
            } else {
                var info = Metadata.info(shot.display)
                if info.date == nil, let raw = shot.raw { info = Metadata.info(raw) }
                let date = info.date ?? Metadata.captureDate(shot.display)
                let sub = folder(template: template, date: date, sourceFolder: shot.files[0].deletingLastPathComponent(), camera: info.camera)
                let dir = sub.isEmpty ? root : root.appendingPathComponent(sub, isDirectory: true)
                do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
                    result.failures.append((dir, error.localizedDescription)); continue
                }
                let base = shot.files[0].deletingPathExtension().lastPathComponent
                let suffix = freeSuffix(base: base, files: files, in: dir)
                for f in files {
                    let name = renamed(f, base: base, suffix: suffix)
                    let dest = dir.appendingPathComponent(name)
                    if dest.standardizedFileURL == f.standardizedFileURL { continue }
                    do {
                        if action == .copy { try fm.copyItem(at: f, to: dest) } else { try fm.moveItem(at: f, to: dest) }
                        result.steps.append(Step(from: f, to: dest, action: action))
                    } catch { result.failures.append((f, error.localizedDescription)) }
                }
            }
            progress?(n + 1)
        }
        return result
    }

    /// Reverses a batch: moved files go back, copies are removed, trashed files are put back.
    public static func undo(_ steps: [Step]) -> [(URL, String)] {
        let fm = FileManager.default
        var failures: [(URL, String)] = []
        for s in steps.reversed() {
            do {
                switch s.action {
                case .copy: try fm.removeItem(at: s.to)
                case .move, .trash:
                    try fm.createDirectory(at: s.from.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: s.to, to: s.from)
                }
            } catch { failures.append((s.to, error.localizedDescription)) }
        }
        return failures
    }

    private static func renamed(_ f: URL, base: String, suffix: String) -> String {
        let name = f.lastPathComponent
        guard !suffix.isEmpty, name.hasPrefix(base) else { return name }
        return base + suffix + String(name.dropFirst(base.count))
    }

    private static func freeSuffix(base: String, files: [URL], in dir: URL) -> String {
        let fm = FileManager.default
        func free(_ s: String) -> Bool {
            files.allSatisfy { !fm.fileExists(atPath: dir.appendingPathComponent(renamed($0, base: base, suffix: s)).path) || dir.appendingPathComponent($0.lastPathComponent).standardizedFileURL == $0.standardizedFileURL }
        }
        if free("") { return "" }
        var n = 1
        while !free("-\(n)") { n += 1 }
        return "-\(n)"
    }
}
