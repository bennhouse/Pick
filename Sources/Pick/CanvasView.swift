import AppKit
import PickCore
import SwiftUI

/// The photo. One CALayer whose contents is a decoded CGImage: changing photo or zooming only
/// swaps the contents and the frame, with every implicit animation off. Handles the culling keys
/// itself (keyDown), so a held arrow key repeats at the system rate without going through menus.
final class CanvasView: NSView {
    weak var session: Session?
    private let imageLayer = CALayer()
    /// Pixel size of the photo itself (for 1:1), may be larger than the image on screen.
    private var photoSize = CGSize(width: 3, height: 2)
    private var hasImage = false
    /// nil = fit; 1 = 100 % (one photo pixel per device pixel); at most 3 (300 %).
    private var zoom: CGFloat?
    static let maxZoom: CGFloat = 3
    /// Point of the photo (0…1, bottom-left origin) at the centre of the view while zoomed.
    private var zoomCenter = CGPoint(x: 0.5, y: 0.5)
    private var sharp = false
    private var dragFrom: CGPoint?
    private var dragged = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "hidden": NSNull()]
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = Self.background.cgColor
    }

    /// The viewer's tone: the one chosen from the right-click menu, else the matte well.
    private static var background: NSColor {
        AppSettings.shared.viewerTone.map { NSColor(white: $0.white, alpha: 1) } ?? .matteWell
    }

    // MARK: Background tone (right-click on the empty viewer, as in Lightroom Classic)

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        // Only on the empty area around the photo.
        if hasImage, imageLayer.frame.contains(p) { return nil }
        let menu = NSMenu()
        for tone in ViewerTone.allCases {
            let item = NSMenuItem(title: tone.title, action: #selector(chooseTone(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tone.rawValue
            item.state = AppSettings.shared.viewerTone == tone ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func chooseTone(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tone = ViewerTone(rawValue: raw) else { return }
        AppSettings.shared.viewerTone = tone
        // A very short fade (0.12 s); the photo does not move.
        let fade = CABasicAnimation(keyPath: "backgroundColor")
        fade.fromValue = layer?.backgroundColor
        fade.duration = Motion.reduceMotion ? 0.15 : 0.12
        layer?.add(fade, forKey: "tone")
        layer?.backgroundColor = Self.background.cgColor
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    /// Longest edge of the view in device pixels: the size screen previews are decoded at.
    var screenPixels: Int {
        let s = window?.backingScaleFactor ?? 2
        let px = Int(max(bounds.width, bounds.height) * s)
        return max(1024, (px + 255) / 256 * 256)
    }

    // MARK: Showing

    func display(_ image: CGImage, photoSize: CGSize?, sharp: Bool) {
        display(image, width: image.width, height: image.height, photoSize: photoSize, sharp: sharp)
    }

    /// `contents` is an IOSurface (previews) or a CGImage (thumbnails).
    func display(_ contents: AnyObject, width: Int, height: Int, photoSize: CGSize?, sharp: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        retire(imageLayer.contents)
        imageLayer.contents = contents
        imageLayer.isHidden = false
        self.sharp = sharp
        var size = CGSize(width: width, height: height)
        if let p = photoSize, p.width > 0, p.height > 0,
           abs(p.width / p.height - size.width / size.height) < 0.02 { size = p }
        self.photoSize = size
        hasImage = true
        place()
        CATransaction.commit()
        refreshCursor()
    }

    /// The picture leaving the screen may hold the last reference to a large surface: keep it a
    /// moment (past Core Animation's commit) and let it go on a background queue, so unmapping it
    /// never costs the main thread.
    private func retire(_ old: Any?) {
        guard let old else { return }
        let box = Retired(old)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            DispatchQueue.global(qos: .utility).async { withExtendedLifetime(box) {} }
        }
    }

    private final class Retired: @unchecked Sendable { let value: Any; init(_ v: Any) { value = v } }

    func clear() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        retire(imageLayer.contents)
        imageLayer.contents = nil
        imageLayer.isHidden = true
        hasImage = false
        CATransaction.commit()
        refreshCursor()
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        place()
        CATransaction.commit()
    }

    private var fitFrame: CGRect {
        let b = bounds
        guard photoSize.width > 0, photoSize.height > 0, b.width > 0, b.height > 0 else { return b }
        let s = min(b.width / photoSize.width, b.height / photoSize.height)
        let w = (photoSize.width * s).rounded(), h = (photoSize.height * s).rounded()
        return CGRect(x: ((b.width - w) / 2).rounded(), y: ((b.height - h) / 2).rounded(), width: w, height: h)
    }

    private var backing: CGFloat { window?.backingScaleFactor ?? 2 }

    /// The fitted picture's zoom, in the same unit (1 = 100 %).
    private var fitZoom: CGFloat { fitFrame.width * backing / max(1, photoSize.width) }

    private func size(at z: CGFloat) -> CGSize {
        CGSize(width: photoSize.width / backing * z, height: photoSize.height / backing * z)
    }

    private func place() {
        // A sharp (full-size) picture at 100 % or more is drawn pixel for pixel (smooth while a
        // zoom animation scales it, or the in-between sizes would shimmer).
        imageLayer.magnificationFilter = sharp && (zoom ?? 0) >= 1 && !zoomAnimating ? .nearest : .linear
        guard let z = zoom else { imageLayer.frame = fitFrame; return }
        let size = size(at: z)
        var origin = CGPoint(x: bounds.midX - zoomCenter.x * size.width, y: bounds.midY - zoomCenter.y * size.height)
        origin.x = size.width > bounds.width ? min(0, max(bounds.width - size.width, origin.x)) : (bounds.width - size.width) / 2
        origin.y = size.height > bounds.height ? min(0, max(bounds.height - size.height, origin.y)) : (bounds.height - size.height) / 2
        origin.x = origin.x.rounded(); origin.y = origin.y.rounded()
        zoomCenter = CGPoint(x: (bounds.midX - origin.x) / size.width, y: (bounds.midY - origin.y) / size.height)
        imageLayer.frame = CGRect(origin: origin, size: size)
    }

    private var zoomAnimating = false
    /// What is on screen now (tests: follows a zoom animation frame by frame).
    var shownFrame: CGRect { imageLayer.presentation()?.frame ?? imageLayer.frame }
    /// Click zoom: quick, but eased so the eye follows where it goes.
    static let zoomDuration: CFTimeInterval = 0.2
    static let zoomCurve = CAMediaTimingFunction(controlPoints: 0.2, 0.75, 0.25, 1)

    /// Zooms to `z` (nil = fit, centred) keeping the photo point under `point` where it is.
    /// `animated` (click, Z, Esc) glides the picture there from where it is now; the wheel and
    /// pinch zoom without animation, since they already follow the hand.
    func setZoom(_ z: CGFloat?, at point: CGPoint?, animated: Bool = false) {
        guard hasImage else { return }
        // Start from what is on screen now, even halfway through another zoom animation.
        let from = imageLayer.presentation()?.frame ?? imageLayer.frame
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let z {
            let frame = imageLayer.frame
            let p = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
            let f = CGPoint(x: min(1, max(0, (p.x - frame.minX) / frame.width)), y: min(1, max(0, (p.y - frame.minY) / frame.height)))
            let size = size(at: z)
            let origin = CGPoint(x: p.x - f.x * size.width, y: p.y - f.y * size.height)
            zoomCenter = CGPoint(x: (bounds.midX - origin.x) / size.width, y: (bounds.midY - origin.y) / size.height)
        } else {
            zoomCenter = CGPoint(x: 0.5, y: 0.5)
        }
        zoom = z
        if animated { zoomAnimating = true }
        place()
        if animated {
            let to = imageLayer.frame
            let bounds = CABasicAnimation(keyPath: "bounds.size")
            bounds.fromValue = NSValue(size: from.size)
            bounds.toValue = NSValue(size: to.size)
            let position = CABasicAnimation(keyPath: "position")
            position.fromValue = NSValue(point: CGPoint(x: from.midX, y: from.midY))
            position.toValue = NSValue(point: CGPoint(x: to.midX, y: to.midY))
            let group = CAAnimationGroup()
            group.animations = [bounds, position]
            group.duration = Self.zoomDuration
            group.timingFunction = Self.zoomCurve
            CATransaction.setCompletionBlock { [weak self] in
                guard let self else { return }
                self.zoomAnimating = false
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.place()
                CATransaction.commit()
            }
            imageLayer.add(group, forKey: "zoom")
        } else {
            imageLayer.removeAnimation(forKey: "zoom")
            zoomAnimating = false
        }
        CATransaction.commit()
        session?.zoomChanged(z)
        refreshCursor()
    }

    var mouseInView: CGPoint? {
        guard let w = window else { return nil }
        let p = convert(w.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(p) ? p : nil
    }

    // MARK: Cursor (as in Lightroom Classic): the system zoom-in magnifier while the photo fits,
    // open hand while zoomed, closed hand while the button is down on it. Only where the canvas itself is under the pointer, so
    // the overlays on top (info, counter, filmstrip) keep the arrow.

    private var cursorArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorArea { removeTrackingArea(cursorArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        cursorArea = area
    }

    override func cursorUpdate(with event: NSEvent) { refreshCursor() }
    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); refreshCursor() }
    override func mouseEntered(with event: NSEvent) { refreshCursor() }

    /// The canvas is the view the pointer is really on: Pick is active, no other window (the
    /// statistics popover, a sheet, another app) is above that spot, and no overlay takes it.
    private var pointerOnCanvas: Bool {
        guard NSApp.isActive, let w = window, mouseInView != nil,
              NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == w.windowNumber
        else { return false }
        return isCanvas(atWindowPoint: w.mouseLocationOutsideOfEventStream)
    }

    private func isCanvas(atWindowPoint p: CGPoint) -> Bool {
        guard let content = window?.contentView else { return false }
        return content.hitTest(content.superview?.convert(p, from: nil) ?? p) === self
    }

    /// The magnifier only on the photo itself (not the background around it) while it fits.
    private func cursor(at p: CGPoint?) -> NSCursor {
        if !hasImage { return .arrow }
        if dragFrom != nil && zoom != nil { return .closedHand }
        if zoom != nil { return .openHand }
        guard let p, imageLayer.frame.contains(p) else { return .arrow }
        return .zoomIn
    }

    private func refreshCursor() {
        guard pointerOnCanvas else { return }
        cursor(at: mouseInView).set()
    }

    /// Test hook: the cursor chosen now, and whether the canvas (not an overlay) is hit at its
    /// centre and near its top-left corner (where the counter bubble sits).
    var cursorReport: String {
        let cursor = cursor(at: CGPoint(x: bounds.midX, y: bounds.midY))
        let name = cursor === NSCursor.zoomIn ? "zoomIn" : cursor === NSCursor.openHand ? "openHand"
            : cursor === NSCursor.closedHand ? "closedHand" : "arrow"
        let centre = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)
        let corner = convert(CGPoint(x: bounds.minX + 30, y: bounds.maxY - 20), to: nil)
        return "cursor=\(name) centreOnCanvas=\(isCanvas(atWindowPoint: centre)) topLeftOnCanvas=\(isCanvas(atWindowPoint: corner))"
    }

    // MARK: Mouse: wheel / pinch = zoom (remembered); click = that zoom at the pointer / back to
    // fit; drag or two-finger scroll = pan

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragFrom = convert(event.locationInWindow, from: nil)
        dragged = false
        refreshCursor()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = dragFrom else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !dragged, hypot(p.x - from.x, p.y - from.y) < 3 { return }
        dragged = true
        guard let z = zoom else { return }
        let size = size(at: z)
        zoomCenter.x -= (p.x - from.x) / size.width
        zoomCenter.y -= (p.y - from.y) / size.height
        dragFrom = p
        CATransaction.begin(); CATransaction.setDisableActions(true)
        place()
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragFrom = nil; refreshCursor() }
        guard !dragged, hasImage else { return }
        let p = convert(event.locationInWindow, from: nil)
        if zoom == nil {
            // Only on the photo, where the magnifier shows: the background around it does nothing.
            guard imageLayer.frame.contains(p) else { return }
            setZoom(CGFloat(AppSettings.shared.clickZoom), at: p, animated: true)
        } else { setZoom(nil, at: nil, animated: true) }
    }

    // The middle button works as the left one: click = zoom / fit, drag = pan.
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { mouseDown(with: event) } else { super.otherMouseDown(with: event) }
    }

    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { mouseDragged(with: event) } else { super.otherMouseDragged(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { mouseUp(with: event) } else { super.otherMouseUp(with: event) }
    }

    /// Zooms by `factor` at `p`, from fit up to 300 %, and remembers where it stopped for clicks.
    private func zoom(by factor: CGFloat, at p: CGPoint) {
        guard hasImage else { return }
        let fit = fitZoom
        var z = (zoom ?? fit) * factor
        z = min(max(Self.maxZoom, fit), z)
        if z <= fit * 1.001 { setZoom(nil, at: nil); return }
        setZoom(z, at: p)
        AppSettings.shared.clickZoom = Double(z)
    }

    /// Test hook: one mouse-wheel notch at the centre.
    func testWheel(up: Bool) { zoom(by: exp((up ? 1 : -1) * 0.12), at: CGPoint(x: bounds.midX, y: bounds.midY)) }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    /// Wheel: moves the zoomed photo up / down; Shift + wheel left / right. Smoothed wheels
    /// (Smooth, Mac Mouse Fix) and trackpads send continuous scrolling, panned as it comes
    /// (Smooth turns Shift + wheel into sideways scrolling itself). ⌘ + wheel zooms: a raw wheel
    /// here, while Smooth sends ⌘ + wheel as a pinch (magnify).
    override func scrollWheel(with event: NSEvent) {
        let precise = event.hasPreciseScrollingDeltas
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // macOS turns Shift + wheel into a sideways scroll: take whichever axis moved.
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        if mods.contains(.command) && !precise {
            guard delta != 0 else { return }
            zoom(by: exp(delta * 0.12), at: convert(event.locationInWindow, from: nil))
        } else if precise {
            pan(dx: event.scrollingDeltaX, dy: -event.scrollingDeltaY)
        } else {
            // A mouse notch counts in lines; one line moves the photo 40 pt.
            if mods.contains(.shift) { pan(dx: delta * 40, dy: 0) } else { pan(dx: 0, dy: -delta * 40) }
        }
    }

    /// Moves the zoomed photo's view by (dx, dy) points (positive = towards the right / top of
    /// the photo).
    private func pan(dx: CGFloat, dy: CGFloat) {
        guard let z = zoom else { return }
        let size = size(at: z)
        zoomCenter.x -= dx / size.width
        zoomCenter.y -= dy / size.height
        CATransaction.begin(); CATransaction.setDisableActions(true)
        place()
        CATransaction.commit()
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard let session else { return super.keyDown(with: event) }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
        switch event.keyCode {
        case 123: session.step(-1); return                     // ←
        case 124: session.step(1); return                      // →
        case 115: session.go(to: 0); return                    // Home
        case 119: session.go(to: session.visible.count - 1); return // End
        case 53: session.escape(); return                      // Esc
        default: break
        }
        guard mods.isEmpty || mods == .shift, let ch = event.charactersIgnoringModifiers?.lowercased(), !ch.isEmpty else {
            return super.keyDown(with: event)
        }
        if handle(ch, isRepeat: event.isARepeat) { return }
        super.keyDown(with: event)
    }

    /// One key of the single view: Z here, the rest is shared with the wall (Session.handleKey).
    @discardableResult
    func handle(_ key: String, isRepeat: Bool = false) -> Bool {
        if key == "z" { if !isRepeat { session?.toggleZoom(at: mouseInView) }; return true }
        return session?.handleKey(key, isRepeat: isRepeat) ?? false
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> CanvasView {
        let v = CanvasView(frame: .zero)
        v.session = Session.shared
        Session.shared.canvas = v
        DispatchQueue.main.async { Session.shared.show() }
        return v
    }
    func updateNSView(_ nsView: CanvasView, context: Context) {}
}
