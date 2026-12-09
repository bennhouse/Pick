import IOSurface
import CoreImage
import Foundation
import ImageIO

/// What the info overlay shows, read from EXIF.
public struct PhotoInfo: Sendable, Equatable {
    public var focalLength: Double?
    public var aperture: Double?
    public var exposure: Double?
    public var iso: Int?
    public var date: Date?
    public var camera: String?
    public var lens: String?
    /// Size of the full image (sensor size for a RAW), after orientation.
    public var pixelWidth = 0
    public var pixelHeight = 0

    public var focalText: String? { focalLength.map { String(format: "%g mm", ($0 * 10).rounded() / 10) } }
    public var apertureText: String? { aperture.map { String(format: "ƒ/%g", ($0 * 10).rounded() / 10) } }
    public var isoText: String? { iso.map { "ISO \($0)" } }
    public var exposureText: String? {
        guard let t = exposure, t > 0 else { return nil }
        if t >= 0.3 { return String(format: "%g s", (t * 10).rounded() / 10) }
        return "1/\(Int((1 / t).rounded())) s"
    }
}

public enum Metadata {
    private static let exifDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()

    public static func info(_ props: [CFString: Any]) -> PhotoInfo {
        var i = PhotoInfo()
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let aux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        i.focalLength = exif[kCGImagePropertyExifFocalLength] as? Double
        i.aperture = exif[kCGImagePropertyExifFNumber] as? Double
        i.exposure = exif[kCGImagePropertyExifExposureTime] as? Double
        i.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
        if let s = (exif[kCGImagePropertyExifDateTimeOriginal] ?? tiff[kCGImagePropertyTIFFDateTime]) as? String {
            i.date = exifDate.date(from: s)
        }
        i.camera = tiff[kCGImagePropertyTIFFModel] as? String
        i.lens = (exif[kCGImagePropertyExifLensModel] ?? aux[kCGImagePropertyExifAuxLensModel]) as? String
        var w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        var h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }
        i.pixelWidth = w; i.pixelHeight = h
        return i
    }

    public static func info(_ url: URL) -> PhotoInfo {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return PhotoInfo() }
        return info(p)
    }

    /// Capture date, falling back to the file's modification date.
    public static func captureDate(_ url: URL) -> Date {
        if let d = info(url).date { return d }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
    }
}

/// 256-bin counts per channel, plus luminance (Rec. 709 weights).
public struct Histogram: Sendable, Equatable {
    public var r = [UInt32](repeating: 0, count: 256)
    public var g = [UInt32](repeating: 0, count: 256)
    public var b = [UInt32](repeating: 0, count: 256)
    public var l = [UInt32](repeating: 0, count: 256)

    /// Computed on a copy of the picture scaled to ≤ 384 px: ~100 k pixels, well under 1 ms.
    public init?(_ image: CGImage) {
        let scale = min(1, 384 / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var i = 0
        while i < px.count {
            let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
            self.r[r] += 1; self.g[g] += 1; self.b[b] += 1
            l[(r * 2126 + g * 7152 + b * 722) / 10000] += 1
            i += 4
        }
    }
}

/// A decoded picture ready for the screen (the layer only has to point at it).
public final class Preview: @unchecked Sendable {
    /// What a CALayer shows: an IOSurface (normally) or the CGImage itself.
    public let contents: AnyObject
    public let width: Int
    public let height: Int
    public let info: PhotoInfo
    public let histogram: Histogram?
    /// True when this image has as many pixels as the full photo (1:1 zoom is real).
    public let isFullSize: Bool

    /// Built on a background thread: the pixels are copied into an IOSurface here, so the main
    /// thread only hands the surface to the layer. Given a CGImage, Core Animation prepared it
    /// (copy + colour matching on the CPU) inside the main thread's commit: 20–45 ms per photo.
    init(image: CGImage, info: PhotoInfo, histogram: Histogram?, isFullSize: Bool) {
        // PICK_CGIMAGE=1 (tests): hand the CGImage itself, to compare both paths.
        contents = (ProcessInfo.processInfo.environment["PICK_CGIMAGE"] == nil ? Surface.make(image) : nil) ?? image
        width = image.width; height = image.height
        self.info = info; self.histogram = histogram; self.isFullSize = isFullSize
    }
}

enum Surface {
    static func make(_ img: CGImage) -> IOSurface? {
        let w = img.width, h = img.height
        let props: [IOSurfacePropertyKey: Any] = [
            .width: w, .height: h, .bytesPerElement: 4,
            .pixelFormat: 0x4247_5241,   // 'BGRA'
        ]
        guard let surface = IOSurface(properties: props) else { return nil }
        let space = (img.colorSpace?.model == .rgb ? img.colorSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        guard let ctx = CGContext(data: surface.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: surface.bytesPerRow, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        // The compositor colour-matches the surface from this profile (on the GPU).
        if let icc = space.copyICCData() { IOSurfaceSetValue(surface, "IOSurfaceColorSpace" as CFString, icc) }
        return surface
    }
}

/// Preview extraction with ImageIO, never on the main thread. A RAW is never demosaiced here: its
/// embedded JPEG preview is used. Every image comes back decoded (kCGImageSourceShouldCacheImmediately),
/// so putting it on screen costs nothing.
public enum PreviewEngine {
    /// Small picture for the filmstrip. Uses the embedded thumbnail when there is one.
    public static func thumbnail(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = source(url) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Picture fitted to `maxPixel` (the window's size in device pixels), with EXIF and histogram.
    /// `maxPixel == nil` returns the largest picture available without demosaicing.
    /// The preview ImageIO hands out for a RAW (often ~1.6k px), in ~35 ms: shown first while the
    /// sharp picture decodes. Nil for other files, or when it is too small to be worth showing.
    public static func quick(_ url: URL) -> Preview? {
        guard FileKind(url: url) == .raw, let src = source(url) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), max(img.width, img.height) >= 1000 else { return nil }
        return Preview(image: img, info: Metadata.info(props), histogram: Histogram(img), isFullSize: false)
    }

    public static func load(_ url: URL, maxPixel: Int?, histogram: Bool = true) -> Preview? {
        guard let src = source(url) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let info = Metadata.info(props)
        let isRaw = FileKind(url: url) == .raw
        let full = max(info.pixelWidth, info.pixelHeight)
        var opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel ?? max(full, 1),
        ]
        if isRaw {
            // The embedded preview only: "Always" would make ImageIO demosaic the RAW.
            opts[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
        } else {
            // A JPG's own EXIF thumbnail is 160 px: decode the image itself (ImageIO scales while
            // decoding, so a reduced size is cheaper than a full decode).
            opts[kCGImageSourceCreateThumbnailFromImageAlways] = true
        }
        var image: CGImage?
        if isRaw {
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            image = embedded(url, maxPixel: maxPixel, orientation: orientation)
        }
        if image == nil { image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) }
        guard var image else { return nil }
        if isRaw, let need = maxPixel, max(image.width, image.height) * 2 < min(need, full > 0 ? full : need) {
            // The RAW holds only a small preview (Lightroom HDR DNGs: 1024 px): render it with
            // Core Image at screen size (draft mode). The full tier decides on its own (nativeRawZoom).
            if let rendered = rawDecode(url, maxPixel: need) { image = rendered }
        }
        let longEdge = max(image.width, image.height)
        let isFull = full == 0 || longEdge >= full - 8
        return Preview(image: image, info: info, histogram: histogram ? Histogram(image) : nil, isFullSize: isFull)
    }

    /// Full demosaic of a RAW with Core Image: used only for true 1:1 zoom when the embedded
    /// preview is smaller than the sensor (many Sony bodies embed 1616 px).
    public static func rawDecode(_ url: URL, maxPixel: Int?) -> CGImage? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        if let m = maxPixel {
            let native = filter.nativeSize
            let s = Double(m) / max(native.width, native.height)
            if s < 1 { filter.scaleFactor = Float(s); filter.isDraftModeEnabled = true }
        }
        guard let out = filter.outputImage else { return nil }
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        return ciContext.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: space)
    }

    /// The largest JPEG inside the RAW (see EmbeddedJPEG), decoded at `maxPixel` (ImageIO decodes
    /// a JPEG at 1/2, 1/4, 1/8 scale directly, so a screen-size picture is cheaper than a full one)
    /// and turned upright with the RAW's orientation (the embedded JPEG has none of its own).
    static func embedded(_ url: URL, maxPixel: Int?, orientation: Int) -> CGImage? {
        for loc in EmbeddedJPEG.candidates(in: url).prefix(3) {
            if let img = decodeEmbedded(url, loc, maxPixel: maxPixel, orientation: orientation) { return img }
        }
        return nil
    }

    private static func decodeEmbedded(_ url: URL, _ loc: EmbeddedJPEG.Location, maxPixel: Int?, orientation: Int) -> CGImage? {
        guard let data = EmbeddedJPEG.data(url, loc),
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
              (p[kCGImagePropertyDepth] as? Int ?? 8) == 8, max(w, h) >= 1024 else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixel ?? max(w, h), max(w, h)),
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return oriented(img, orientation)
    }

    /// Applies an EXIF orientation (1…8) by redrawing; 1 returns the image as is.
    static func oriented(_ img: CGImage, _ o: Int) -> CGImage {
        guard (2...8).contains(o) else { return img }
        let w = CGFloat(img.width), h = CGFloat(img.height)
        let swapped = o >= 5
        let W = swapped ? h : w, H = swapped ? w : h
        guard let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        // Transforms in CG's bottom-left space for each EXIF orientation.
        var t = CGAffineTransform.identity
        switch o {
        case 2: t = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 3: t = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 4: t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case 5: t = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case 6: t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case 7: t = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        default: break
        }
        ctx.concatenate(t)
        ctx.interpolationQuality = .none
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? img
    }

    nonisolated(unsafe) private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    private static func source(_ url: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }
}
