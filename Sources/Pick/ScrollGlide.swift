import AppKit

/// Smooth scrolling of a scroll view to a target offset, driven by the display (CADisplayLink):
/// 0.25 s, easing out. A new target starts from wherever the view is, so repeated moves (a held
/// arrow key) keep gliding instead of jumping. NSClipView's own animator scrolling was unreliable
/// here (sometimes no animation at all, sometimes a jump).
@MainActor
final class ScrollGlide: NSObject {
    private weak var scrollView: NSScrollView?
    private let vertical: Bool
    private var link: CADisplayLink?
    private var from: CGFloat = 0, to: CGFloat = 0, start: CFTimeInterval = 0
    var duration: CFTimeInterval = 0.25

    init(_ scrollView: NSScrollView, vertical: Bool) {
        self.scrollView = scrollView
        self.vertical = vertical
    }

    /// Where the view is now along the axis.
    var offset: CGFloat {
        guard let c = scrollView?.contentView else { return 0 }
        return vertical ? c.bounds.minY : c.bounds.minX
    }

    /// Where the view is heading (its current offset when not gliding).
    var target: CGFloat { link != nil ? to : offset }

    func go(to target: CGFloat, animated: Bool = true) {
        guard let sv = scrollView else { return }
        guard animated, sv.window != nil else { stop(); set(target); return }
        // The clock starts on the first frame drawn: the first display-link callback can come
        // ~50 ms later (the photo change is still finishing), which made the strip start halfway.
        from = offset; to = target; start = 0
        if link == nil {
            let l = sv.displayLink(target: self, selector: #selector(step))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    func stop() { link?.invalidate(); link = nil }

    @objc private func step(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        if start == 0 { start = now - max(l.duration, 1.0 / 120) }   // one frame in
        let p = min(1, (now - start) / duration)
        let eased = 1 - pow(1 - p, 3)            // ease-out cubic
        set(from + (to - from) * CGFloat(eased))
        if p >= 1 { stop() }
    }

    private func set(_ v: CGFloat) {
        guard let sv = scrollView else { return }
        let c = sv.contentView
        c.scroll(to: vertical ? NSPoint(x: c.bounds.minX, y: v.rounded()) : NSPoint(x: v.rounded(), y: c.bounds.minY))
        sv.reflectScrolledClipView(c)
    }
}
