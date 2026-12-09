import Foundation

/// Finds the largest JPEG stored inside a RAW without decoding anything. ImageIO only hands out the
/// preview it knows about (1616 px on a Sony A7 IV, whose ARW also holds a full-size JpgFromRaw in
/// IFD2), so the file structure is read directly:
///   TIFF-based (ARW, NEF, CR2, DNG, ORF, RW2, PEF, SRW): every IFD in the chain and their SubIFDs,
///     JPEGInterchangeFormat/Length pairs and single-strip JPEG-compressed images
///   RAF: the JPEG offset/length in the header
///   CR3: the first track of the ISO media file (the full-size JPEG)
/// Only offsets are read; the bytes of the chosen JPEG are read afterwards in one go.
public enum EmbeddedJPEG {
    public struct Location: Sendable { public let offset: Int; public let length: Int }

    public static func largest(in url: URL) -> Location? { candidates(in: url).first }

    /// Every JPEG found, largest first.
    public static func candidates(in url: URL) -> [Location] {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        let size = Int((try? fh.seekToEnd()) ?? 0)
        guard size > 16 else { return [] }
        let r = Reader(fh: fh, size: size)
        guard let head = r.bytes(0, 16) else { return [] }
        var found: [Location] = []
        if head.starts(with: Array("FUJIFILMCCD-RAW".utf8)) {
            if let off = r.u32(84, big: true), let len = r.u32(88, big: true) { found.append(Location(offset: Int(off), length: Int(len))) }
        } else if head.count >= 12, Array(head[4..<8]) == Array("ftyp".utf8) {
            found += cr3(r)
        } else if head[0] == 0x49 && head[1] == 0x49 || head[0] == 0x4D && head[1] == 0x4D {
            found += tiff(r, base: 0)
        }
        // Keep only what really is a JPEG inside the file, largest first.
        return found
            .filter { $0.offset > 0 && $0.length > 1024 && $0.offset + $0.length <= size }
            .sorted { $0.length > $1.length }
            .filter { r.bytes($0.offset, 2) == [0xFF, 0xD8] }
    }

    public static func data(_ url: URL, _ loc: Location) -> Data? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        try? fh.seek(toOffset: UInt64(loc.offset))
        return try? fh.read(upToCount: loc.length)
    }

    // MARK: TIFF

    private static func tiff(_ r: Reader, base: Int) -> [Location] {
        guard let b = r.bytes(base, 8) else { return [] }
        let big = b[0] == 0x4D
        // 42 = TIFF; ORF uses "RO"/"SR", RW2 uses 0x55: the IFD layout is the same.
        guard let first = r.u32(base + 4, big: big) else { return [] }
        var out: [Location] = []
        var queue: [Int] = [Int(first)]
        var seen = Set<Int>()
        while let ifd = queue.popLast() {
            let at = base + ifd
            guard ifd > 0, seen.insert(at).inserted, seen.count < 64, let n = r.u16(at, big: big), n < 1000 else { continue }
            var jOff: Int?, jLen: Int?, strips: [Int] = [], counts: [Int] = [], compression = 0, photometric = 0, bits = 8
            for i in 0..<Int(n) {
                let e = at + 2 + i * 12
                guard let tag = r.u16(e, big: big), let type = r.u16(e + 2, big: big), let count = r.u32(e + 4, big: big) else { break }
                let values = r.values(e, type: Int(type), count: Int(count), big: big, base: base)
                switch tag {
                case 0x0201: jOff = values.first.map { base + $0 }
                case 0x0202: jLen = values.first
                case 0x0111: strips = values.map { base + $0 }
                case 0x0117: counts = values
                case 0x0103: compression = values.first ?? 0
                case 0x0106: photometric = values.first ?? 0
                case 0x0102: bits = values.first ?? 8
                case 0x014A: queue += values                      // SubIFDs
                case 0x8769: queue += values                      // EXIF IFD (some makers keep previews there)
                default: break
                }
            }
            if let o = jOff, let l = jLen { out.append(Location(offset: o, length: l)) }
            // A lossless-JPEG strip of sensor data (CFA 32803, LinearRaw 34892, >8 bits) is not a picture.
            if compression == 6 || compression == 7, strips.count == 1, counts.count == 1, bits == 8,
               photometric != 32803, photometric != 34892 {
                out.append(Location(offset: strips[0], length: counts[0]))
            }
            if let next = r.u32(at + 2 + Int(n) * 12, big: big), next > 0 { queue.append(Int(next)) }
        }
        return out
    }

    // MARK: CR3 (ISO base media)

    private static func cr3(_ r: Reader) -> [Location] {
        guard let moov = r.box("moov", in: 0..<r.size) else { return [] }
        var out: [Location] = []
        // The first track holds the full-size JPEG: trak/mdia/minf/stbl → stsz (size), co64/stco (offset).
        guard let trak = r.box("trak", in: moov),
              let mdia = r.box("mdia", in: trak), let minf = r.box("minf", in: mdia),
              let stbl = r.box("stbl", in: minf), let stsz = r.box("stsz", in: stbl) else { return [] }
        // stsz: version/flags (4), sample_size (4), sample_count (4), then sizes.
        var len = Int(r.u32(stsz.lowerBound + 4, big: true) ?? 0)
        if len == 0 { len = Int(r.u32(stsz.lowerBound + 12, big: true) ?? 0) }
        if let co64 = r.box("co64", in: stbl), let hi = r.u32(co64.lowerBound + 8, big: true), let lo = r.u32(co64.lowerBound + 12, big: true) {
            out.append(Location(offset: Int(hi) << 32 | Int(lo), length: len))
        } else if let stco = r.box("stco", in: stbl), let off = r.u32(stco.lowerBound + 8, big: true) {
            out.append(Location(offset: Int(off), length: len))
        }
        return out
    }

    // MARK: Reading

    private final class Reader {
        let fh: FileHandle
        let size: Int
        init(fh: FileHandle, size: Int) { self.fh = fh; self.size = size }

        func bytes(_ at: Int, _ n: Int) -> [UInt8]? {
            guard at >= 0, n > 0, at + n <= size else { return nil }
            try? fh.seek(toOffset: UInt64(at))
            guard let d = try? fh.read(upToCount: n), d.count == n else { return nil }
            return [UInt8](d)
        }
        func u16(_ at: Int, big: Bool) -> UInt16? {
            guard let b = bytes(at, 2) else { return nil }
            return UInt16(Self.int(b[...], big: big))
        }
        func u32(_ at: Int, big: Bool) -> UInt32? {
            guard let b = bytes(at, 4) else { return nil }
            return UInt32(Self.int(b[...], big: big))
        }
        static func int(_ b: ArraySlice<UInt8>, big: Bool) -> Int {
            var v = 0
            if big { for x in b { v = v << 8 | Int(x) } } else { for x in b.reversed() { v = v << 8 | Int(x) } }
            return v
        }
        /// Integer values of an IFD entry (SHORT, LONG or IFD types), inline or at their offset.
        func values(_ entry: Int, type: Int, count: Int, big: Bool, base: Int) -> [Int] {
            let width: Int
            switch type { case 3: width = 2; case 4, 13: width = 4; default: return [] }
            guard count > 0, count < 4096 else { return [] }
            let start = count * width <= 4 ? entry + 8 : base + Int(u32(entry + 8, big: big) ?? 0)
            guard let raw = bytes(start, count * width) else { return [] }
            return (0..<count).map { i in Self.int(raw[(i * width)..<(i * width + width)], big: big) }
        }
        /// First box of a type within a range (payload range returned).
        func box(_ type: String, in range: Range<Int>) -> Range<Int>? {
            var at = range.lowerBound
            let want = Array(type.utf8)
            while at + 8 <= range.upperBound {
                guard let s = u32(at, big: true), let t = bytes(at + 4, 4) else { return nil }
                var len = Int(s), header = 8
                if s == 1, let hi = u32(at + 8, big: true), let lo = u32(at + 12, big: true) { len = Int(hi) << 32 | Int(lo); header = 16 }
                if s == 0 { len = range.upperBound - at }
                guard len >= header else { return nil }
                if t == want { return (at + header)..<min(at + len, range.upperBound) }
                at += len
            }
            return nil
        }
    }
}
