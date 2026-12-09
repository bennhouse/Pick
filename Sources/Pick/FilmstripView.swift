import AppKit
import PickCore
import SwiftUI

/// Horizontal strip of thumbnails under the photo (NSCollectionView: only visible cells exist, so
/// 2000+ photos cost nothing). No scroll bars; the wheel scrolls sideways. Clicking a thumbnail
/// shows that photo; the canvas keeps the keyboard.
final class FilmstripView: NSScrollView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    static let height: CGFloat = 90
    static let minHeight: CGFloat = height * 0.5
    static let maxHeight: CGFloat = height * 1.5
    /// Space above and below the thumbnails.
    static let pad: CGFloat = 9
    /// Thumbnail cell proportions (104 × 72 at the default height).
    static let itemAspect: CGFloat = 104 / 72
    /// Next selection scrolls the clicked thumbnail to the middle (set by a click).
    private var centreNext = false
    private lazy var glide = ScrollGlide(self, vertical: false)
    weak var session: Session?
    private let collection = StripCollection()
    private let flow = NSCollectionViewFlowLayout()
    private var selected = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        let layout = flow
        layout.scrollDirection = .horizontal
        layout.itemSize = NSSize(width: 104, height: 72)
        layout.minimumLineSpacing = 4
        layout.minimumInteritemSpacing = 4
        layout.sectionInset = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsetsZero
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.backgroundColors = [.clear]
        collection.register(ThumbItem.self, forItemWithIdentifier: ThumbItem.id)
        documentView = collection
        hasHorizontalScroller = false
        hasVerticalScroller = false
        drawsBackground = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
    }

    required init?(coder: NSCoder) { fatalError() }

    private var shots: [Shot] { session?.visible ?? [] }

    /// Thumbnails sized to the bar's height (it can be dragged taller or shorter) and centred in it.
    override func tile() {
        // NSCollectionView turns its scroll view's scroller back on, which (with "Always show
        // scroll bars") took 15 pt at the bottom: the strip looked off-centre.
        hasHorizontalScroller = false
        hasVerticalScroller = false
        super.tile()
        let h = max(20, contentView.bounds.height - 2 * Self.pad).rounded(.down)
        let size = NSSize(width: (h * Self.itemAspect).rounded(), height: h)
        let pad = max(0, ((contentView.bounds.height - h) / 2).rounded(.down))
        guard flow.itemSize != size || flow.sectionInset.top != pad else { return }
        // While the strip is dragged taller or shorter, one thumbnail stays exactly where it is on
        // screen and the others grow or shrink around it: the selected one when it shows, else
        // the first one showing. (Keeping a proportion of the total width drifted sideways.)
        glide.stop()
        let clip = contentView.bounds
        func frame(_ i: Int) -> CGRect? { collection.layoutAttributesForItem(at: IndexPath(item: i, section: 0))?.frame }
        var anchor: (index: Int, screenX: CGFloat)?
        if selected >= 0, selected < shots.count, let f = frame(selected), f.intersects(clip) {
            anchor = (selected, f.minX - clip.minX)
        } else if let first = collection.indexPathsForVisibleItems().map(\.item).min(), let f = frame(first) {
            anchor = (first, f.minX - clip.minX)
        }
        flow.itemSize = size
        flow.sectionInset = NSEdgeInsets(top: pad, left: 8, bottom: pad, right: 8)
        flow.invalidateLayout()
        collection.layoutSubtreeIfNeeded()
        guard let anchor, let f = frame(anchor.index) else { return }
        let x = max(0, min(f.minX - anchor.screenX, collection.frame.width - contentView.bounds.width))
        contentView.scroll(to: NSPoint(x: x, y: 0))
        reflectScrolledClipView(contentView)
    }

    func reload() {
        selected = -1
        collection.reloadData()
        if let s = session { select(s.position) }
    }

    func select(_ index: Int) {
        let old = selected
        selected = index
        for i in [old, index] where i >= 0 && i < shots.count {
            (collection.item(at: IndexPath(item: i, section: 0)) as? ThumbItem)?.isCurrent = i == index
        }
        guard index >= 0, index < shots.count,
              let f = collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
        let centre = centreNext
        centreNext = false
        // Measure against where the strip is heading, so a held key never falls behind.
        var visible = contentView.bounds
        visible.origin.x = glide.target
        let maxX = max(0, collection.frame.width - visible.width)
        var x: CGFloat
        if centre || !old.isValidNeighbour(of: index) {
            // A click (or a jump): that photo comes to the middle.
            x = f.midX - visible.width / 2
        } else {
            // Keys: the strip follows only as far as needed, one cell of margin so the next photo
            // shows too; a held arrow key makes it slide steadily.
            let margin = f.width + 8
            if f.minX < visible.minX + margin { x = f.minX - margin }
            else if f.maxX > visible.maxX - margin { x = f.maxX + margin - visible.width }
            else { return }
        }
        x = max(0, min(x, maxX))
        guard abs(x - visible.minX) > 0.5 else { return }
        scroll(toX: x, animated: window != nil && selected >= 0 && old >= 0)
    }

    /// Glides the strip to `x` (see ScrollGlide).
    private func scroll(toX x: CGFloat, animated: Bool) { glide.go(to: x, animated: animated) }

    /// Tests: where the strip is scrolled to now (follows a glide), and a click on cell `i`.
    var scrollX: CGFloat { contentView.bounds.minX }
    /// Tests: the selected thumbnail's left edge on screen, and its width.
    var selectedOnScreen: (x: CGFloat, width: CGFloat)? {
        guard selected >= 0, let f = collection.layoutAttributesForItem(at: IndexPath(item: selected, section: 0))?.frame else { return nil }
        return (f.minX - contentView.bounds.minX, f.width)
    }
    func testClick(_ i: Int) { collectionView(collection, didSelectItemsAt: [IndexPath(item: i, section: 0)]) }

    func refresh(_ ids: [String]) {
        for id in ids {
            guard let i = shots.firstIndex(where: { $0.id == id }),
                  let item = collection.item(at: IndexPath(item: i, section: 0)) as? ThumbItem,
                  let s = session else { continue }
            item.tags = s.tags(shots[i])
        }
    }

    func thumbReady(_ id: String) {
        for item in collection.visibleItems() {
            guard let t = item as? ThumbItem, t.shotID == id else { continue }
            t.image = session?.thumbs.image(id)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // A mouse wheel scrolls sideways here.
        glide.stop()
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
            var o = contentView.bounds.origin
            o.x = max(0, min(o.x - step, collection.frame.width - contentView.bounds.width))
            contentView.scroll(to: o)
            reflectScrolledClipView(contentView)
        } else {
            super.scrollWheel(with: event)
        }
    }

    // MARK: Data source / delegate

    func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { shots.count }

    func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = cv.makeItem(withIdentifier: ThumbItem.id, for: indexPath) as! ThumbItem
        let shot = shots[indexPath.item]
        item.shotID = shot.id
        item.view.toolTip = shot.title
        item.image = session?.thumbnail(shot)
        item.tags = session?.tags(shot) ?? Tags()
        item.isCurrent = indexPath.item == selected
        return item
    }

    func collectionView(_ cv: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        cv.deselectAll(nil)
        centreNext = true
        if let i = indexPaths.first?.item { session?.go(to: i) }
        centreNext = false
        if let canvas = session?.canvas { window?.makeFirstResponder(canvas) }
    }
}

/// Never takes the keyboard away from the canvas.
final class StripCollection: NSCollectionView {
    override var acceptsFirstResponder: Bool { false }
}

final class ThumbItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("thumb")
    var shotID = ""
    private let imageLayer = CALayer()
    private let ring = CALayer()
    private let badge = CATextLayer()
    private let labelBar = CALayer()
    private let flagLayer = CALayer()

    var image: CGImage? { didSet { noAnim { imageLayer.contents = image; layoutLayers() } } }
    /// Corner radius of the picture: 4 in the filmstrip, 6 in the gallery.
    var cornerRadius: CGFloat = 4 { didSet { noAnim { layoutLayers() } } }
    var tags = Tags() { didSet { noAnim { updateTags() } } }
    var isCurrent = false { didSet { noAnim { ring.isHidden = !isCurrent } } }

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        view = v
        for l in [imageLayer, ring, badge, labelBar, flagLayer] {
            l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "opacity": NSNull(), "string": NSNull(), "backgroundColor": NSNull()]
            v.layer?.addSublayer(l)
        }
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        imageLayer.masksToBounds = true
        // Selected thumbnail: a sharp 2 pt frame in `strong`, no shadow, no enlargement.
        ring.borderWidth = 2
        ring.borderColor = NSColor.matteStrong.cgColor
        ring.isHidden = true
        badge.fontSize = 10
        badge.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        badge.foregroundColor = NSColor.matteStrong.cgColor
        badge.shadowOpacity = 0.9; badge.shadowRadius = 1.5; badge.shadowOffset = .zero
        badge.contentsScale = 2
        badge.alignmentMode = .left
        labelBar.cornerRadius = 3
    }

    override func viewDidLayout() { super.viewDidLayout(); noAnim { layoutLayers() } }

    private func noAnim(_ f: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); f(); CATransaction.commit()
    }

    /// The picture fitted in the cell (4 pt inside it), so its corners are the picture's own.
    private var pictureFrame: CGRect {
        let box = view.bounds.insetBy(dx: 4, dy: 4)
        guard let image, image.width > 0, image.height > 0, box.width > 0, box.height > 0 else { return box }
        let s = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
        let w = (CGFloat(image.width) * s).rounded(), h = (CGFloat(image.height) * s).rounded()
        return CGRect(x: (box.midX - w / 2).rounded(), y: (box.midY - h / 2).rounded(), width: w, height: h)
    }

    private func layoutLayers() {
        let p = pictureFrame
        imageLayer.frame = p
        imageLayer.cornerRadius = cornerRadius
        imageLayer.contentsScale = view.window?.backingScaleFactor ?? 2
        ring.frame = p.insetBy(dx: -3, dy: -3)
        ring.cornerRadius = cornerRadius + 3
        badge.frame = CGRect(x: p.minX + 4, y: p.minY + 2, width: max(0, p.width - 24), height: 14)
        // Label: a 6 pt desaturated dot, never a thick coloured frame.
        labelBar.frame = CGRect(x: p.minX + 5, y: p.maxY - 11, width: 6, height: 6)
        flagLayer.frame = CGRect(x: p.maxX - 17, y: p.minY + 3, width: 13, height: 13)
    }

    private func updateTags() {
        imageLayer.opacity = tags.flag == .reject ? 0.35 : 1
        badge.string = tags.rating > 0 ? String(repeating: "★", count: tags.rating) : ""
        labelBar.backgroundColor = labelColor(tags.label)?.cgColor
        labelBar.isHidden = tags.label == .none
        switch tags.flag {
        case .pick: flagLayer.contents = symbol("flag.fill", .matteStrong)
        case .reject: flagLayer.contents = symbol("xmark", .matteDanger)
        case .none: flagLayer.contents = nil
        }
        flagLayer.contentsGravity = .resizeAspect
    }
}

/// Label colours, desaturated (matte): they mark a photo without pulling the eye from it.
func labelColor(_ l: ColorLabel) -> NSColor? {
    func c(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    switch l {
    case .none: return nil
    case .red: return c(0xC96A63)
    case .yellow: return c(0xC9B25C)
    case .green: return c(0x6BA38A)
    case .blue: return c(0x6A8DB5)
    case .purple: return c(0x9A7FB2)
    }
}

/// An SF Symbol rendered to a CGImage for a layer.
func symbol(_ name: String, _ color: NSColor, size: CGFloat = 13) -> CGImage? {
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: [color]))
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return nil }
    var rect = CGRect(origin: .zero, size: img.size)
    let scale: CGFloat = 2
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * scale), pixelsHigh: Int(rect.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    rep?.size = rect.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = rep.flatMap { NSGraphicsContext(bitmapImageRep: $0) }
    img.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
    return rep?.cgImage ?? img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
}

struct FilmstripRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> FilmstripView {
        let v = FilmstripView(frame: .zero)
        v.session = Session.shared
        Session.shared.filmstrip = v
        DispatchQueue.main.async { v.reload() }
        return v
    }
    func updateNSView(_ nsView: FilmstripView, context: Context) {}
}

private extension Int {
    /// One step away (← →): the strip follows; anything else (Home, End, filters) centres.
    func isValidNeighbour(of other: Int) -> Bool { self >= 0 && abs(self - other) <= 1 }
}
