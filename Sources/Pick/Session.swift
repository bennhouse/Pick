import AppKit
import Combine
import PickCore
import SwiftUI

enum ShotFilter: Hashable {
    case all, picks, rejects, unflagged, minRating(Int), label(ColorLabel)

    func matches(_ t: Tags) -> Bool {
        switch self {
        case .all: true
        case .picks: t.flag == .pick
        case .rejects: t.flag == .reject
        case .unflagged: t.flag == .none
        case .minRating(let n): t.rating >= n
        case .label(let l): t.label == l
        }
    }

    var title: String {
        switch self {
        case .all: "All Photos"
        case .picks: "Picks"
        case .rejects: "Rejects"
        case .unflagged: "Unflagged"
        case .minRating(let n): String(repeating: "★", count: n) + " or more"
        case .label(let l): (l.xmpName ?? "No") + " Label"
        }
    }
}

/// The cull in progress: folder, visible order, position, tags and undo. Lives on the main thread
/// and publishes only small values; the canvas and the filmstrip (AppKit) are driven directly,
/// so changing photo never goes through a SwiftUI diff.
@MainActor
final class Session: ObservableObject {
    static let shared = Session()

    @Published private(set) var folder: URL?
    @Published private(set) var shots: [Shot] = []
    @Published private(set) var visible: [Shot] = []
    @Published private(set) var position = 0
    @Published var filter: ShotFilter = .all { didSet { if filter != oldValue { refilter(keep: current?.id) } } }
    @Published private(set) var info: PhotoInfo?
    @Published private(set) var histogram: Histogram?
    @Published private(set) var currentTags = Tags()
    @Published private(set) var isLoading = false
    /// Zoom of the photo: nil = fit to the window, 1 = 100 % (one photo pixel per screen pixel).
    @Published private(set) var zoom: CGFloat?
    var zoomed: Bool { zoom != nil }
    /// Memory cards mounted now (volumes with a DCIM folder).
    @Published private(set) var cards: [URL] = Catalog.cards()
    /// A card with several photo folders, waiting for the user to choose one.
    @Published var cardChoice: CardLayout?
    /// The window is in full screen (the toolbar is hidden then).
    @Published private(set) var fullScreen = false
    /// Photos visible in the gallery window now (indices into `visible`), for its range bubble.
    @Published var wallRange: ClosedRange<Int>?
    /// The wall of thumbnails instead of the single photo.
    @Published var gallery = false { didSet { if gallery != oldValue { galleryChanged() } } }
    @Published var notice: String?
    @Published private(set) var tagsVersion = 0
    /// Picks in the whole folder (the counter shows picks / total).
    @Published private(set) var pickCount = 0
    /// Bumped whenever the undo stack changes (for the Edit menu).
    @Published private(set) var undoVersion = 0

    let cache = PreviewCache()
    let thumbs = ThumbnailCache()
    let xmp = XMPWriter()
    let undoManager = UndoManager()
    private(set) var store: TagStore?
    weak var canvas: CanvasView?
    weak var filmstrip: FilmstripView?
    weak var wall: WallView?
    private var indexByID: [String: Int] = [:]
    private var shotByID: [String: Shot] = [:]
    private var bag = Set<AnyCancellable>()
    private var navStart: CFTimeInterval = 0
    private var navLogged = true
    private let settings = AppSettings.shared

    var current: Shot? { visible.indices.contains(position) ? visible[position] : nil }

    private init() {
        cache.radius = settings.cacheRadius
        cache.nativeRawZoom = settings.nativeRawZoom
        cache.onReady = { [weak self] id, tier in self?.previewReady(id, tier) }
        thumbs.onReady = { [weak self] id in self?.thumbReady(id) }
        xmp.onError = { [weak self] url, err in self?.notice = "Could not write \(url.lastPathComponent): \(err.localizedDescription)" }
        undoManager.levelsOfUndo = 500
        // One explicit group per edit (see register(_:)), whatever triggered it.
        undoManager.groupsByEvent = false
        settings.$cacheRadius.dropFirst().sink { [weak self] in self?.cache.radius = $0; self?.show() }.store(in: &bag)
        settings.$gridSize.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.wall?.applySize() }.store(in: &bag)
        settings.$nativeRawZoom.dropFirst().sink { [weak self] in self?.cache.nativeRawZoom = $0 }.store(in: &bag)
        // Changes that alter the list itself: read the folder again, staying on the same photo.
        Publishers.Merge3(settings.$pairRawJpeg.dropFirst().map { _ in () },
                          settings.$includeSubfolders.dropFirst().map { _ in () },
                          settings.$sort.dropFirst().map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.reload() }.store(in: &bag)
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            ws.publisher(for: n).receive(on: RunLoop.main).sink { [weak self] _ in self?.cards = Catalog.cards() }.store(in: &bag)
        }
        settings.$writeXMP.dropFirst().filter { $0 }.sink { [weak self] _ in self?.writeAllSidecars() }.store(in: &bag)
    }

    // MARK: Opening

    /// Opens a folder, or the folder of a file (then starts on that file). A memory card (its root
    /// or its DCIM folder) is read through its DCF layout first: one photo folder opens directly,
    /// several are offered in a chooser.
    func open(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if isDir.boolValue, CardLayout.dcim(for: url) != nil {
            openCard(url)
            return
        }
        openFolder(url, isDir: isDir.boolValue)
    }

    func openCard(_ url: URL) {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let layout = CardLayout.read(url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.isLoading = false
                    guard let layout, !layout.folders.isEmpty else {
                        self.notice = "No photos on \(url.lastPathComponent)."
                        return
                    }
                    if layout.folders.count == 1 { self.openFolder(layout.folders[0].url, isDir: true) }
                    else { self.cardChoice = layout }
                }
            }
        }
    }

    /// From the card chooser: one folder, or every photo of the card (DCIM, with subfolders).
    func openCardFolder(_ url: URL) {
        cardChoice = nil
        openFolder(url, isDir: true)
    }

    private func openFolder(_ url: URL, isDir: Bool) {
        let isDir = ObjCBool(isDir)
        let dir = isDir.boolValue ? url : url.deletingLastPathComponent()
        let start = isDir.boolValue ? nil : url
        flushPending()
        undoManager.removeAllActions()
        undoVersion += 1
        cache.clear(); thumbs.clear()
        folder = dir
        store = TagStore(folder: dir)
        filter = .all
        NSDocumentController.shared.noteNewRecentDocumentURL(dir)
        scan(dir) { [weak self] shots in
            guard let self else { return }
            let target = start.flatMap { s in shots.first { $0.files.contains(s.standardizedFileURL) || $0.files.contains(s) } }?.id
            self.install(shots, keep: target)
        }
    }

    func reload() {
        guard let dir = folder else { return }
        let keep = current?.id
        cache.clear()
        scan(dir) { [weak self] shots in self?.install(shots, keep: keep) }
    }

    private func scan(_ dir: URL, then: @escaping ([Shot]) -> Void) {
        isLoading = true
        let recursive = settings.includeSubfolders, pair = settings.pairRawJpeg, byDate = settings.sort == .captureTime
        let readXMP = settings.writeXMP
        DispatchQueue.global(qos: .userInitiated).async {
            var shots = Catalog.scan(dir, recursive: recursive, pairRawJpeg: pair)
            if byDate {
                var dates = [Date](repeating: .distantPast, count: shots.count)
                dates.withUnsafeMutableBufferPointer { buf in
                    DispatchQueue.concurrentPerform(iterations: shots.count) { buf[$0] = Metadata.captureDate(shots[$0].display) }
                }
                shots = zip(shots, dates).sorted { $0.1 == $1.1 ? $0.0.id.localizedStandardCompare($1.0.id) == .orderedAscending : $0.1 < $1.1 }.map(\.0)
            }
            // Sidecars written by Lightroom & co. win over what Pick stored.
            var fromXMP: [String: Tags] = [:]
            if readXMP {
                for s in shots where FileManager.default.fileExists(atPath: s.sidecar.path) {
                    if let t = XMP.read(s.sidecar) { fromXMP[s.id] = t }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.folder == dir else { return }
                    if !fromXMP.isEmpty { self.store?.merge(fromXMP) }
                    self.isLoading = false
                    then(shots)
                }
            }
        }
    }

    private func countPicks() {
        pickCount = shots.reduce(0) { $0 + (store?[$1.id].flag == .pick ? 1 : 0) }
    }

    private func install(_ shots: [Shot], keep: String?) {
        self.shots = shots
        countPicks()
        shotByID = Dictionary(shots.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        refilter(keep: keep)
    }

    /// Recomputes the visible list. Stays on `keep` when it is still visible, else on the photo now
    /// at the same place (the next one).
    private func refilter(keep: String?) {
        let f = filter
        visible = f == .all ? shots : shots.filter { f.matches(store?[$0.id] ?? Tags()) }
        indexByID = Dictionary(visible.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let k = keep, let i = indexByID[k] { position = i } else { position = min(position, max(0, visible.count - 1)) }
        filmstrip?.reload()
        wall?.reload()
        show()
    }

    // MARK: Navigation

    func go(to index: Int) {
        guard !visible.isEmpty else { return }
        let i = max(0, min(visible.count - 1, index))
        guard i != position else { return }
        position = i
        show()
    }

    func step(_ delta: Int) { go(to: position + delta) }

    /// Puts the current photo on screen with the best picture already in memory, and moves the
    /// cache window.
    func show() {
        guard let shot = current else {
            canvas?.clear(); info = nil; histogram = nil; currentTags = Tags(); return
        }
        navStart = CACurrentMediaTime(); navLogged = false
        cache.screenPixels = canvas?.screenPixels ?? 3000
        cache.focus(visible, at: position)
        currentTags = store?[shot.id] ?? Tags()
        thumbs.request(shot)
        present(shot)
        if zoomed { cache.requestFull(shot) }
        filmstrip?.select(position)
        wall?.select(position)
    }

    private func galleryChanged() {
        if gallery { DispatchQueue.main.async { self.wall?.reload() } }
        else { DispatchQueue.main.async { if let c = self.canvas { c.window?.makeFirstResponder(c) }; self.show() } }
    }

    /// F: full screen without the toolbar; the counter bubble, filmstrip and info stay.
    func toggleFullScreen() {
        guard let w = canvas?.window ?? wall?.window ?? NSApp.mainWindow else { return }
        // SwiftUI's single Window scene comes with full screen turned off (.fullScreenNone).
        w.collectionBehavior.remove(.fullScreenNone)
        w.collectionBehavior.insert(.fullScreenPrimary)
        w.toggleFullScreen(nil)
    }

    /// Esc: back to fit first, then out of full screen.
    func escape() {
        if zoomed { canvas?.setZoom(nil, at: nil, animated: true) }
        else if fullScreen { toggleFullScreen() }
    }

    func fullScreenChanged(_ on: Bool) { fullScreen = on }

    /// Double-click in the wall: that photo, in the single view.
    func openSingle(_ index: Int) {
        go(to: index)
        setGallery(false)
    }

    /// Photo ⇄ gallery, with the short cross-fade the views declare (the only animated change:
    /// photo changes, zoom and the filmstrip stay instant).
    func setGallery(_ on: Bool) {
        guard on != gallery, folder != nil || !on else { return }
        withAnimation(.easeInOut(duration: 0.22)) { gallery = on }
    }

    private func present(_ shot: Shot) {
        let full = zoomed ? cache.fullPreview(shot.id) : nil
        if let p = full ?? cache.preview(shot.id) {
            canvas?.display(p.contents, width: p.width, height: p.height, photoSize: CGSize(width: p.info.pixelWidth, height: p.info.pixelHeight), sharp: full != nil || p.isFullSize)
            info = p.info
            if let h = cache.preview(shot.id)?.histogram ?? p.histogram { histogram = h }
            logTiming(shot, full != nil ? "full" : "screen")
        } else if let t = thumbs.image(shot.id) {
            canvas?.display(t, photoSize: nil, sharp: false)
            info = nil; histogram = nil
        } else {
            canvas?.clear()
            info = nil; histogram = nil
        }
    }

    private func previewReady(_ id: String, _ tier: PreviewCache.Tier) {
        guard let shot = current, shot.id == id else { return }
        if tier == .full && !zoomed { return }
        present(shot)
    }

    private func thumbReady(_ id: String) {
        filmstrip?.thumbReady(id)
        wall?.thumbReady(id)
        if let shot = current, shot.id == id, cache.preview(id) == nil { present(shot) }
    }

    func thumbnail(_ shot: Shot) -> CGImage? {
        if let t = thumbs.image(shot.id) { return t }
        thumbs.request(shot)
        return nil
    }

    func tags(_ shot: Shot) -> Tags { store?[shot.id] ?? Tags() }

    // MARK: Zoom

    /// Z (and a click): the remembered zoom at the pointer, or back to fit.
    func toggleZoom(at point: CGPoint? = nil) {
        guard current != nil else { return }
        canvas?.setZoom(zoomed ? nil : CGFloat(settings.clickZoom), at: point, animated: true)
    }

    /// Called by the canvas whenever its zoom changes.
    func zoomChanged(_ z: CGFloat?) {
        let was = zoom
        zoom = z
        guard let shot = current else { return }
        if z != nil { cache.requestFull(shot) }
        if (was == nil) != (z == nil) { present(shot) }
    }

    // MARK: Keys (single view and wall)

    /// One culling key. Returns false when the key means nothing to Pick.
    @discardableResult
    func handleKey(_ key: String, isRepeat: Bool = false) -> Bool {
        switch key {
        case "right", "→": step(1)
        case "left", "←": step(-1)
        case "p" where !isRepeat: setFlag(.pick)
        case "x" where !isRepeat: setFlag(.reject)
        case "u" where !isRepeat: setFlag(.none)
        case "1", "2", "3", "4", "5": if !isRepeat { setRating(Int(key)!) }
        case "0", "~", "`": if !isRepeat { setRating(0) }
        // Colour labels on 6–9, as in Lightroom (Purple has no key there either).
        case "6", "7", "8", "9": if !isRepeat, let l = ColorLabel(rawValue: Int(key)! - 5) { toggleLabel(l) }
        case " ": step(1)
        case "f" where !isRepeat: toggleFullScreen()
        default: return false
        }
        return true
    }

    // MARK: Tagging

    func setFlag(_ f: Flag) {
        edit(f == .pick ? "Pick" : f == .reject ? "Reject" : "Unflag") { $0.flag = f }
        if settings.autoAdvance { step(1) }
    }

    func setRating(_ n: Int) {
        edit(n == 0 ? "Clear Rating" : "Rating") { $0.rating = n }
        if settings.autoAdvance { step(1) }
    }

    /// 6…9 (and the Photo menu): sets the label, or removes it when the photo already has it.
    func toggleLabel(_ l: ColorLabel) {
        edit("Label") { $0.label = $0.label == l ? .none : l }
    }

    private func edit(_ name: String, _ change: (inout Tags) -> Void) {
        guard let shot = current, let store else { return }
        let before = store[shot.id]
        var after = before
        change(&after)
        guard after != before else { return }
        apply(TagChange(before: [shot.id: before], after: [shot.id: after]), name: name)
    }

    /// Applies a change and registers its inverse, so undo and redo both come through here (and
    /// rewrite the sidecars as well).
    private func apply(_ change: TagChange, name: String) {
        guard let store else { return }
        for (id, t) in change.after {
            store[id] = t
            if settings.writeXMP, let s = shotByID[id] { xmp.write(t, to: s.sidecar) }
        }
        register(name) { s in s.apply(change.inverted, name: name) }
        tagsVersion += 1
        countPicks()
        filmstrip?.refresh(Array(change.after.keys))
        wall?.refresh(Array(change.after.keys))
        // Undo/redo brings the photo back on screen.
        if undoManager.isUndoing || undoManager.isRedoing, let id = change.after.keys.first, let i = indexByID[id], i != position {
            position = i; show()
        }
        if filter != .all, let c = current, !filter.matches(store[c.id]) {
            refilter(keep: nil)
        } else if filter != .all, undoManager.isUndoing || undoManager.isRedoing {
            refilter(keep: change.after.keys.first)
        }
        currentTags = current.map { store[$0.id] } ?? Tags()
    }

    private func writeAllSidecars() {
        guard let store else { return }
        for (id, t) in store.tags { if let s = shotByID[id] { xmp.write(t, to: s.sidecar) } }
    }

    func flushPending() {
        store?.save()
        xmp.flush()
    }

    // MARK: Batch

    func shots(for action: Organizer.Action) -> [Shot] {
        let want: Flag = action == .trash ? .reject : .pick
        return shots.filter { tags($0).flag == want }
    }

    func organize(_ action: Organizer.Action, root: URL, template: String, done: @escaping (Organizer.Result) -> Void) {
        let list = shots(for: action)
        guard !list.isEmpty else { return }
        flushPending()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Organizer.run(list, action: action, root: root, template: template)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if action != .copy { self.registerBatchUndo(result.steps, name: action == .trash ? "Move to Trash" : "Move Photos") }
                    else { self.registerBatchUndo(result.steps, name: "Copy Photos") }
                    if !result.failures.isEmpty {
                        self.notice = "\(result.failures.count) file(s) could not be processed: \(result.failures[0].1)"
                    }
                    if action != .copy { self.reload() }
                    done(result)
                }
            }
        }
    }

    private func registerBatchUndo(_ steps: [Organizer.Step], name: String) {
        guard !steps.isEmpty else { return }
        register(name) { s in
            let failures = Organizer.undo(steps)
            if !failures.isEmpty { s.notice = "\(failures.count) file(s) could not be put back." }
            s.reload()
        }
    }

    /// Registers an undo action in a group of its own. While undoing or redoing, the manager has
    /// its own group open and the registration goes to the opposite stack.
    private func register(_ name: String, _ action: @escaping (Session) -> Void) {
        let own = !undoManager.isUndoing && !undoManager.isRedoing
        if own { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { s in MainActor.assumeIsolated { action(s) } }
        undoManager.setActionName(name)
        if own { undoManager.endUndoGrouping() }
        DispatchQueue.main.async { self.undoVersion += 1 }
    }

    // MARK: Timing (PICK_TIMING=<file>)

    private func logTiming(_ shot: Shot, _ tier: String) {
        guard !navLogged, let path = ProcessInfo.processInfo.environment["PICK_TIMING"] else { return }
        navLogged = true
        let ms = (CACurrentMediaTime() - navStart) * 1000
        let line = String(format: "%@\t%@\t%.2f ms\tcached=%d\n", shot.name, tier, ms, cache.cachedCount)
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? line.write(toFile: path, atomically: true, encoding: .utf8) }
    }
}
