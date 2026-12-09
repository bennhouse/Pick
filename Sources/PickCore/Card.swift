import Foundation

/// A camera memory card read through its DCF layout (Design rule for Camera File system, used by
/// every camera maker): photos live in DCIM/<3 digits><5 characters>, e.g. 100MSDCF (Sony),
/// 100CANON, 100NCD50 / 100NIKON, 100_FUJI, 100OLYMP, 100_PANA, 100PENTX / 100RICOH, 100LEICA,
/// 100GOPRO, 100MEDIA (DJI), 100APPLE. A camera opens a new one every 999 photos, or when the
/// user asks for a new folder (some bodies name them by date: 10061120 = folder 100, 20 Nov).
/// Video folders outside DCIM (Sony PRIVATE/M4ROOT, Canon/Panasonic PRIVATE/AVCHD…) are ignored.
public struct CardFolder: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let count: Int
    public let first: Date?
    public let last: Date?
    public let brand: String?
    /// First photo, for a preview.
    public let sample: URL?
}

public struct CardLayout: Sendable {
    /// The card's root (the volume, or the folder that holds DCIM).
    public let root: URL
    public let dcim: URL
    public let name: String
    /// Photo folders in DCF order, only those holding photos.
    public let folders: [CardFolder]
    public var total: Int { folders.reduce(0) { $0 + $1.count } }
    /// Most common maker among the folders.
    public var brand: String? {
        let names = folders.compactMap(\.brand)
        return Dictionary(grouping: names, by: { $0 }).max { $0.value.count < $1.value.count }?.key
    }

    /// The DCIM folder for a card root, DCIM itself, or a folder inside it; nil when `url` is not
    /// part of a card.
    public static func dcim(for url: URL) -> URL? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if url.lastPathComponent.uppercased() == "DCIM" { return url }
        for name in ["DCIM", "dcim"] {
            let d = url.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: d.path, isDirectory: &isDir), isDir.boolValue { return d }
        }
        return nil
    }

    /// Reads the card's layout: each photo folder with its count, dates and maker. Only folder
    /// listings and file dates are read (no photo is opened), so it is quick even on a slow card.
    public static func read(_ url: URL) -> CardLayout? {
        guard let dcim = dcim(for: url) else { return nil }
        let fm = FileManager.default
        let root = dcim.deletingLastPathComponent()
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .isRegularFileKey]
        let subs = ((try? fm.contentsOfDirectory(at: dcim, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var folders: [CardFolder] = []
        for f in subs {
            let files = ((try? fm.contentsOfDirectory(at: f, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [])
                .filter { FileKind(url: $0) != nil }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard !files.isEmpty else { continue }
            // A RAW + JPG pair counts as one photo, as Pick shows it.
            let photos = Set(files.map { $0.deletingPathExtension().lastPathComponent.lowercased() }).count
            let dates = files.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            folders.append(CardFolder(url: f, name: f.lastPathComponent, count: photos, first: dates.min(), last: dates.max(),
                                      brand: brand(folder: f.lastPathComponent, files: files), sample: files.first))
        }
        // Photos straight in DCIM (some phones and action cameras).
        let loose = ((try? fm.contentsOfDirectory(at: dcim, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [])
            .filter { FileKind(url: $0) != nil }
        if !loose.isEmpty {
            let dates = loose.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            folders.insert(CardFolder(url: dcim, name: "DCIM", count: Set(loose.map { $0.deletingPathExtension().lastPathComponent.lowercased() }).count,
                                      first: dates.min(), last: dates.max(), brand: brand(folder: "", files: loose), sample: loose.first), at: 0)
        }
        let values = try? root.resourceValues(forKeys: [.volumeNameKey, .isVolumeKey])
        let name = values?.isVolume == true ? (values?.volumeName ?? root.lastPathComponent) : root.lastPathComponent
        return CardLayout(root: root, dcim: dcim, name: name, folders: folders)
    }

    /// Maker from the DCF folder suffix, else from the file names (DSC_ Nikon, _DSC/DSC Sony…).
    static func brand(folder: String, files: [URL]) -> String? {
        let s = folder.uppercased()
        let suffixes: [(String, String)] = [
            ("MSDCF", "Sony"), ("CANON", "Canon"), ("EOS", "Canon"), ("NIKON", "Nikon"), ("NCD", "Nikon"), ("_FUJI", "Fujifilm"),
            ("OLYMP", "OM System"), ("OMSYS", "OM System"), ("_PANA", "Panasonic"), ("PENTX", "Pentax"), ("RICOH", "Ricoh"),
            ("LEICA", "Leica"), ("GOPRO", "GoPro"), ("MEDIA", "DJI"), ("APPLE", "Apple"), ("HASBL", "Hasselblad"), ("SIGMA", "Sigma"),
        ]
        for (k, v) in suffixes where s.contains(k) { return v }
        let exts = Set(files.map { $0.pathExtension.lowercased() })
        let byExt: [(String, String)] = [("arw", "Sony"), ("cr3", "Canon"), ("cr2", "Canon"), ("nef", "Nikon"), ("raf", "Fujifilm"),
                                         ("orf", "OM System"), ("rw2", "Panasonic"), ("pef", "Pentax")]
        for (e, v) in byExt where exts.contains(e) { return v }
        return nil
    }
}
