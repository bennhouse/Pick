import CryptoKit
import Foundation

public enum Flag: String, Codable, Sendable { case none, pick, reject }

/// Colour labels in Lightroom's default order (⌘1 … ⌘5), written to XMP by name.
public enum ColorLabel: Int, Codable, CaseIterable, Sendable {
    case none = 0, red, yellow, green, blue, purple

    public var xmpName: String? {
        switch self {
        case .none: nil
        case .red: "Red"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        }
    }

    public init(xmpName: String) {
        self = Self.allCases.first { $0.xmpName?.lowercased() == xmpName.lowercased() } ?? .none
    }
}

public struct Tags: Codable, Equatable, Sendable {
    public var flag: Flag = .none
    public var rating = 0
    public var label: ColorLabel = .none
    public init(flag: Flag = .none, rating: Int = 0, label: ColorLabel = .none) {
        self.flag = flag; self.rating = rating; self.label = label
    }
    public var isEmpty: Bool { self == Tags() }
}

/// One undoable edit: the tags of some shots before and after.
public struct TagChange: Sendable {
    public var before: [String: Tags]
    public var after: [String: Tags]
    public var inverted: TagChange { TagChange(before: after, after: before) }
    public init(before: [String: Tags], after: [String: Tags]) { self.before = before; self.after = after }
}

/// Tags of the opened folder, keyed by shot id. Saved (debounced) as JSON in
/// ~/Library/Application Support/Pick/, never next to the photos; XMP sidecars are written on top
/// when the user turns them on.
public final class TagStore {
    public private(set) var tags: [String: Tags] = [:]
    private let file: URL
    private let folderPath: String
    private var saveWork: DispatchWorkItem?

    public init(folder: URL) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pick/Folders", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        folderPath = folder.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(folder.standardizedFileURL.path.utf8))
        let name = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        file = base.appendingPathComponent(name + ".json")
        if let d = try? Data(contentsOf: file), let t = try? JSONDecoder().decode(Stored.self, from: d) { tags = t.tags }
    }

    private struct Stored: Codable { var folder: String; var tags: [String: Tags] }

    public subscript(id: String) -> Tags {
        get { tags[id] ?? Tags() }
        set {
            tags[id] = newValue.isEmpty ? nil : newValue
            scheduleSave()
        }
    }

    /// Takes tags read from XMP sidecars (they win over the stored ones).
    public func merge(_ other: [String: Tags]) {
        for (k, v) in other { tags[k] = v.isEmpty ? nil : v }
        scheduleSave()
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    public func save() {
        saveWork?.cancel(); saveWork = nil
        let snapshot = Stored(folder: folderPath, tags: tags)
        if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: file, options: .atomic) }
    }
}
