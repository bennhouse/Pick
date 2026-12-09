import Foundation
import ImageIO

/// Sliding window of decoded previews around the current photo, plus the full-size picture of the
/// current photo only. Everything outside the window is dropped at once, so memory stays flat
/// whatever the size of the folder. Decoding runs on a bounded queue (4 at a time); jobs that
/// leave the window are cancelled before they start, and results that arrive too late are dropped.
/// All methods are called on the main thread; `onReady` is called there too.
public final class PreviewCache {
    public enum Tier: Sendable { case screen, full }

    public var radius = 3 { didSet { trim() } }
    /// Longest edge of a screen preview, in device pixels (the window's size).
    public var screenPixels = 3000
    /// Decode the RAW itself for the full-size tier when its embedded preview is smaller.
    public var nativeRawZoom = true
    public var onReady: ((String, Tier) -> Void)?

    private var screen: [String: Preview] = [:]
    private var full: (id: String, preview: Preview)?
    private var jobs: [String: Operation] = [:]
    private var fullJob: (id: String, op: Operation)?
    private var wanted: [String] = []
    private var currentID: String?
    private var pressure: DispatchSourceMemoryPressure?

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        q.name = "Pick.previews"
        return q
    }()

    public init() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            self.radius = 1
            if let f = self.full { self.full = nil; self.discard([f.preview]) }
        }
        src.resume()
        pressure = src
    }

    public func preview(_ id: String) -> Preview? { screen[id] }
    public func fullPreview(_ id: String) -> Preview? { full?.id == id ? full?.preview : nil }
    public var cachedCount: Int { screen.count }

    /// Moves the window to `index` in `shots` (the visible order).
    public func focus(_ shots: [Shot], at index: Int) {
        guard shots.indices.contains(index) else { clear(); return }
        let current = shots[index]
        currentID = current.id
        // Priority order: current, next, previous, then outwards (forward first: culling goes forward).
        var order: [Shot] = [current]
        for d in 1...max(1, radius) {
            if index + d < shots.count { order.append(shots[index + d]) }
            if index - d >= 0 { order.append(shots[index - d]) }
        }
        wanted = order.map(\.id)
        trim()
        for (n, shot) in order.enumerated() where screen[shot.id] == nil || jobs[shot.id] != nil {
            let priority: Operation.QueuePriority = n == 0 ? .veryHigh : n <= 2 ? .high : .normal
            if let op = jobs[shot.id] { op.queuePriority = priority; continue }
            enqueueScreen(shot, priority: priority)
        }
        if full?.id != current.id, let f = full { full = nil; discard([f.preview]) }
        if let f = fullJob, f.id != current.id { f.op.cancel(); fullJob = nil }
        // The full-size picture follows as soon as the screen preview is there, so a 1:1 zoom is
        // normally ready before the key is pressed.
        if screen[current.id] != nil, jobs[current.id] == nil { enqueueFull(current) }
    }

    /// Asks for the full-size picture now (zoom pressed before it was loaded).
    public func requestFull(_ shot: Shot) {
        guard full?.id != shot.id else { return }
        if let f = fullJob, f.id == shot.id { f.op.queuePriority = .veryHigh; return }
        enqueueFull(shot, priority: .veryHigh)
    }

    public func clear() {
        queue.cancelAllOperations()
        discard(Array(screen.values) + (full.map { [$0.preview] } ?? []))
        jobs = [:]; fullJob = nil; screen = [:]; full = nil; wanted = []; currentID = nil
    }

    private func trim() {
        let keep = Set(wanted.prefix(1 + 2 * radius))
        for (id, op) in jobs where !keep.contains(id) { op.cancel(); jobs[id] = nil }
        var dropped: [Preview] = []
        for id in screen.keys where !keep.contains(id) { if let p = screen.removeValue(forKey: id) { dropped.append(p) } }
        discard(dropped)
    }

    /// Frees pictures on a background queue: unmapping a 130 MB surface took several ms of the
    /// main thread on every photo change.
    private func discard(_ previews: [Preview]) {
        guard !previews.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { withExtendedLifetime(previews) {} }
    }

    private func enqueueScreen(_ shot: Shot, priority: Operation.QueuePriority) {
        let px = screenPixels, url = shot.display, id = shot.id
        let op = BlockOperation()
        op.addExecutionBlock { [weak op, weak self] in
            guard let op, !op.isCancelled else { return }
            // RAW: the small ImageIO preview first when the sharp one costs a full-size JPEG decode.
            if let q = PreviewEngine.quick(url), max(q.width, q.height) * 5 < px * 4 {
                DispatchQueue.main.async {
                    guard let self, self.jobs[id] === op, self.screen[id] == nil else { return }
                    self.screen[id] = q
                    self.onReady?(id, .screen)
                }
                if op.isCancelled { return }
            }
            let p = PreviewEngine.load(url, maxPixel: px)
            DispatchQueue.main.async {
                guard let self, self.jobs[id] === op else { return }
                self.jobs[id] = nil
                guard let p, self.wanted.contains(id) else { return }
                if let old = self.screen[id] { self.discard([old]) }
                self.screen[id] = p
                self.onReady?(id, .screen)
                if id == self.currentID { self.enqueueFull(shot) }
            }
        }
        op.queuePriority = priority
        jobs[id] = op
        queue.addOperation(op)
    }

    private func enqueueFull(_ shot: Shot, priority: Operation.QueuePriority = .normal) {
        guard full?.id != shot.id, fullJob?.id != shot.id else { return }
        let id = shot.id, url = shot.display, raw = shot.raw, native = nativeRawZoom
        let op = BlockOperation()
        op.addExecutionBlock { [weak op, weak self] in
            guard let op, !op.isCancelled else { return }
            var p = PreviewEngine.load(url, maxPixel: nil, histogram: false)
            // The embedded preview is smaller than the sensor: demosaic the RAW for a real 1:1.
            if native, let p0 = p, !p0.isFullSize, url == raw, !op.isCancelled,
               let img = PreviewEngine.rawDecode(url, maxPixel: nil) {
                p = Preview(image: img, info: p0.info, histogram: nil, isFullSize: true)
            }
            DispatchQueue.main.async {
                guard let self, self.fullJob?.op === op else { return }
                self.fullJob = nil
                guard let p, id == self.currentID else { return }
                self.full = (id, p)
                self.onReady?(id, .full)
            }
        }
        op.queuePriority = priority
        fullJob = (id, op)
        queue.addOperation(op)
    }
}

/// Filmstrip thumbnails: small, many, bounded by count. Loaded on their own queue so they never
/// delay the main preview.
public final class ThumbnailCache {
    private let cache = NSCache<NSString, CGImage>()
    private var pending: [String: Operation] = [:]
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .utility
        q.name = "Pick.thumbnails"
        return q
    }()
    public var maxPixel = 512
    public var onReady: ((String) -> Void)?

    /// Bounded by memory (~250 MB, about 350 thumbnails of 512 px), not by count.
    public init() { cache.totalCostLimit = 250 << 20 }

    public func image(_ id: String) -> CGImage? { cache.object(forKey: id as NSString) }

    public func request(_ shot: Shot) {
        let id = shot.id
        guard cache.object(forKey: id as NSString) == nil, pending[id] == nil else { return }
        let url = shot.display, px = maxPixel
        let op = BlockOperation()
        op.addExecutionBlock { [weak op, weak self] in
            guard let op, !op.isCancelled else { return }
            let img = PreviewEngine.thumbnail(url, maxPixel: px)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending[id] = nil
                guard let img else { return }
                self.cache.setObject(img, forKey: id as NSString, cost: img.bytesPerRow * img.height)
                self.onReady?(id)
            }
        }
        pending[id] = op
        queue.addOperation(op)
    }

    /// Drops requests for cells that scrolled away.
    public func cancel(except keep: Set<String>) {
        for (id, op) in pending where !keep.contains(id) { op.cancel(); pending[id] = nil }
    }

    public func clear() {
        queue.cancelAllOperations(); pending = [:]; cache.removeAllObjects()
    }
}
