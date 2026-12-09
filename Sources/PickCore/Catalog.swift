import Foundation

public enum FileKind: Sendable {
    case raw, jpeg, image

    static let rawExt: Set<String> = ["arw", "cr3", "cr2", "nef", "nrw", "raf", "orf", "dng", "rw2", "pef", "srw", "3fr", "iiq"]
    static let jpegExt: Set<String> = ["jpg", "jpeg"]
    static let imageExt: Set<String> = ["heic", "heif", "hif", "png", "tif", "tiff"]

    public init?(url: URL) {
        let ext = url.pathExtension.lowercased()
        if Self.rawExt.contains(ext) { self = .raw }
        else if Self.jpegExt.contains(ext) { self = .jpeg }
        else if Self.imageExt.contains(ext) { self = .image }
        else { return nil }
    }
}

/// One photo as the user culls it: a single file, or a RAW and a JPG sharing a base name
/// (when pairing is on). Tags and batch actions apply to every file of the shot.
public struct Shot: Identifiable, Hashable, Sendable {
    /// Path of the shot relative to the opened folder, without extension when it is a pair.
    public let id: String
    public let files: [URL]
    public let raw: URL?

    /// File shown on screen: the JPG of a pair (camera-rendered at full size), else the only file.
    public var display: URL { files.first { FileKind(url: $0) != .raw } ?? files[0] }
    public var name: String { display.lastPathComponent }
    public var isPair: Bool { files.count > 1 }
    /// Sidecar in the Lightroom / Capture One convention: base name + .xmp, one for a pair.
    public var sidecar: URL { files[0].deletingPathExtension().appendingPathExtension("xmp") }
    /// Label for the filmstrip and title: "MNU08284" or "MNU08284.ARW + JPG".
    public var title: String {
        guard isPair else { return name }
        let base = files[0].deletingPathExtension().lastPathComponent
        return base + "." + files.map { $0.pathExtension.uppercased() }.joined(separator: " + ")
    }
}

public enum Catalog {
    /// Lists the photos of a folder, sorted by file name the way Finder does (capture order for
    /// camera numbering). Hidden files are skipped. Subfolders are read when `recursive` is set, or
    /// always for a memory card (a folder holding DCIM, or DCIM itself).
    public static func scan(_ folder: URL, recursive: Bool, pairRawJpeg: Bool) -> [Shot] {
        let fm = FileManager.default
        let deep = recursive || isCard(folder)
        var urls: [URL] = []
        let keys: [URLResourceKey] = [.isRegularFileKey]
        if deep {
            let e = fm.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let u = e?.nextObject() as? URL { if FileKind(url: u) != nil { urls.append(u) } }
        } else {
            urls = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [])
                .filter { FileKind(url: $0) != nil }
        }
        urls = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        let root = folder.standardizedFileURL.path
        func rel(_ u: URL) -> String {
            let p = u.standardizedFileURL.path
            return p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : p
        }
        // Path without extension, computed from the real file (standardizing a path that does
        // not exist leaves /private/tmp unresolved, so the base name can't be standardized itself).
        func base(_ u: URL) -> String { (rel(u) as NSString).deletingPathExtension }

        var shots: [Shot] = []
        if pairRawJpeg {
            var groups: [String: [URL]] = [:]
            var order: [String] = []
            for u in urls {
                let key = base(u).lowercased()
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(u)
            }
            for key in order {
                let g = groups[key]!
                // Only a RAW with a JPG (or HEIF) makes a unit; two images that merely share a name
                // (photo.png + photo.tif) stay separate.
                let raws = g.filter { FileKind(url: $0) == .raw }
                let others = g.filter { FileKind(url: $0) != .raw }
                if raws.count == 1, others.count == 1 {
                    shots.append(Shot(id: base(g[0]), files: [raws[0], others[0]], raw: raws[0]))
                } else {
                    for u in g { shots.append(single(u, rel(u))) }
                }
            }
        } else {
            shots = urls.map { single($0, rel($0)) }
        }
        return shots.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    private static func single(_ u: URL, _ id: String) -> Shot {
        Shot(id: id, files: [u], raw: FileKind(url: u) == .raw ? u : nil)
    }

    public static func isCard(_ folder: URL) -> Bool {
        if folder.lastPathComponent.uppercased() == "DCIM" { return true }
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("DCIM").path, isDirectory: &dir) && dir.boolValue
    }

    /// Mounted volumes that look like memory cards (a DCIM folder at their root).
    public static func cards() -> [URL] {
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return vols.filter { $0.path != "/" && isCard($0) }
    }
}
