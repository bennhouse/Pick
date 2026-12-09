import AppKit
import PickCore
import SwiftUI

/// The gallery: every visible photo in a grid (NSCollectionView, so only the cells on screen
/// exist). Click selects, double-click (or Return) opens the photo in the single view; the
/// culling keys work here too. The cell size follows the − / + buttons and ⌘− / ⌘+.
final class WallView: NSScrollView, NSCollectionViewDataSource {
    static let sizes: [CGFloat] = [110, 140, 180, 230, 300, 390]
    weak var session: Session?
    private let collection = WallCollection()
    private let layout = NSCollectionViewFlowLayout()
    private var selected = -1
    private lazy var glide = ScrollGlide(self, vertical: true)

    override init(frame: NSRect) {
        super.init(frame: frame)
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 8
        layout.minimumInteritemSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.isSelectable = false
        collection.backgroundColors = [.clear]
        collection.register(ThumbItem.self, forItemWithIdentifier: ThumbItem.id)
        collection.wall = self
        documentView = collection
        hasHorizontalScroller = false
        hasVerticalScroller = false
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        applySize()
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @objc private func boundsChanged() { updateRange() }

    /// First–last photo showing in the window (a cell counts when at least half of it shows).
    func updateRange() {
        let visible = contentView.bounds
        guard let attrs = collection.collectionViewLayout?.layoutAttributesForElements(in: visible) else { return }
        let shown = attrs.compactMap { a -> Int? in
            guard let i = a.indexPath?.item else { return nil }
            let cut = a.frame.intersection(visible)
            return cut.height >= a.frame.height / 2 ? i : nil
        }
        let range = shown.min().flatMap { lo in shown.max().map { lo...$0 } }
        if session?.wallRange != range { session?.wallRange = range }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var shots: [Shot] { session?.visible ?? [] }

    /// No scroll bars: NSCollectionView turns them back on by itself.
    override func tile() {
        hasHorizontalScroller = false
        hasVerticalScroller = false
        super.tile()
        DispatchQueue.main.async { self.updateRange() }   // window resized: other photos show
    }

    /// Cell width for the current grid zoom (3:2 cells).
    func applySize() {
        let i = max(0, min(Self.sizes.count - 1, AppSettings.shared.gridSize))
        let w = Self.sizes[i]
        layout.itemSize = NSSize(width: w, height: (w * 2 / 3 + 8).rounded())
        layout.invalidateLayout()
        if selected >= 0 { DispatchQueue.main.async { self.scrollTo(self.selected, animated: false) } }
    }

    func reload() {
        selected = -1
        collection.reloadData()
        collection.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { self.updateRange() }
        if let s = session { select(s.position, animated: false) }
        window?.makeFirstResponder(collection)
    }

    func select(_ index: Int, animated: Bool = true) {
        let old = selected
        selected = index
        for i in [old, index] where i >= 0 && i < shots.count {
            (collection.item(at: IndexPath(item: i, section: 0)) as? ThumbItem)?.isCurrent = i == index
        }
        scrollTo(index, animated: animated)
    }

    /// Brings a photo fully into view. A photo cut by the edge (clicked, or reached with the
    /// arrows) slides in with a short animation, scrolling only as far as needed; when the
    /// gallery opens it is centred at once.
    private func scrollTo(_ index: Int, animated: Bool) {
        guard index >= 0, index < shots.count,
              let f = collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
        let visible = contentView.bounds
        let margin: CGFloat = 12
        let maxY = max(0, collection.frame.height - visible.height)
        var y = visible.minY
        if !animated {
            guard f.minY < visible.minY || f.maxY > visible.maxY else { return }
            y = f.midY - visible.height / 2
        } else if f.minY < visible.minY + margin {
            y = f.minY - margin
        } else if f.maxY > visible.maxY - margin {
            y = f.maxY + margin - visible.height
        } else { return }
        y = max(0, min(y, maxY))
        guard abs(y - visible.minY) > 0.5 else { return }
        glide.go(to: y, animated: animated)
    }

    /// Items per row, for ↑ ↓.
    var columns: Int {
        let w = contentView.bounds.width - layout.sectionInset.left - layout.sectionInset.right
        return max(1, Int((w + layout.minimumInteritemSpacing) / (layout.itemSize.width + layout.minimumInteritemSpacing)))
    }

    func index(at event: NSEvent) -> Int? {
        let p = collection.convert(event.locationInWindow, from: nil)
        return collection.indexPathForItem(at: p)?.item
    }

    func refresh(_ ids: [String]) {
        guard let s = session else { return }
        for item in collection.visibleItems() {
            guard let t = item as? ThumbItem, ids.contains(t.shotID),
                  let i = collection.indexPath(for: item)?.item, i < shots.count else { continue }
            t.tags = s.tags(shots[i])
        }
    }

    func thumbReady(_ id: String) {
        for item in collection.visibleItems() {
            guard let t = item as? ThumbItem, t.shotID == id else { continue }
            t.image = session?.thumbs.image(id)
        }
    }

    func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { shots.count }

    func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = cv.makeItem(withIdentifier: ThumbItem.id, for: indexPath) as! ThumbItem
        let shot = shots[indexPath.item]
        item.shotID = shot.id
        item.view.toolTip = shot.title
        item.image = session?.thumbnail(shot)
        item.tags = session?.tags(shot) ?? Tags()
        item.cornerRadius = 6
        item.isCurrent = indexPath.item == selected
        return item
    }
}

/// Takes the keyboard in the gallery and turns clicks into selection / opening.
final class WallCollection: NSCollectionView {
    weak var wall: WallView?
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let s = wall?.session, let i = wall?.index(at: event) else { return }
        if event.clickCount >= 2 { s.openSingle(i) } else { s.go(to: i) }
    }

    override func keyDown(with event: NSEvent) {
        guard let s = wall?.session, let wall else { return super.keyDown(with: event) }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
        switch event.keyCode {
        case 123: s.step(-1); return                           // ←
        case 124: s.step(1); return                            // →
        case 126: s.step(-wall.columns); return                // ↑
        case 125: s.step(wall.columns); return                 // ↓
        case 36, 76: s.openSingle(s.position); return          // Return / Enter
        case 53: s.escape(); return                            // Esc
        case 115: s.go(to: 0); return
        case 119: s.go(to: s.visible.count - 1); return
        default: break
        }
        guard mods.isEmpty || mods == .shift, let ch = event.charactersIgnoringModifiers?.lowercased(),
              ch != " ", s.handleKey(ch, isRepeat: event.isARepeat) else { return super.keyDown(with: event) }
    }
}

struct WallRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> WallView {
        let v = WallView(frame: .zero)
        v.session = Session.shared
        Session.shared.wall = v
        DispatchQueue.main.async { v.reload() }
        return v
    }
    func updateNSView(_ nsView: WallView, context: Context) {}
}
