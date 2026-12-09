import Foundation
import PickCore

/// `Pick --selftest <folder> [scratch]`: no window. Indexes the folder, times preview extraction
/// for every photo (screen size and full size), then checks XMP roundtrip/merge and the batch
/// organizer on copies in a scratch folder. The photos in <folder> are only read.
enum SelfTest {
    static func run(_ args: [String]) -> Int32 {
        guard let path = args.first else { print("usage: Pick --selftest <folder> [scratch]"); return 2 }
        let folder = URL(fileURLWithPath: path)
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print(ok ? "ok   \(what)" : "FAIL \(what)"); if !ok { failures += 1 } }

        var t = Date()
        let shots = Catalog.scan(folder, recursive: false, pairRawJpeg: true)
        if ProcessInfo.processInfo.environment["PICK_DEBUG"] != nil { for s in shots { print("  id: \(s.id)") } }
        print(String(format: "index: %d shots (%d pairs) in %.1f ms", shots.count, shots.filter(\.isPair).count, -t.timeIntervalSinceNow * 1000))

        for shot in shots.prefix(40) {
            t = Date()
            let s = PreviewEngine.load(shot.display, maxPixel: 3000)
            let ts = -t.timeIntervalSinceNow * 1000
            t = Date()
            let f = PreviewEngine.load(shot.display, maxPixel: nil, histogram: false)
            let tf = -t.timeIntervalSinceNow * 1000
            t = Date()
            let th = PreviewEngine.thumbnail(shot.display, maxPixel: 256)
            let tt = -t.timeIntervalSinceNow * 1000
            let i = s?.info
            print(String(format: "%-28@ screen %4dx%-4d %6.1f ms | full %4dx%-4d %6.1f ms %@ | thumb %3dx%-3d %5.1f ms | sensor %dx%d | %@ %@ %@ %@",
                         shot.title as NSString, s?.width ?? 0, s?.height ?? 0, ts,
                         f?.width ?? 0, f?.height ?? 0, tf, (f?.isFullSize == true ? "1:1" : "small") as NSString,
                         th?.width ?? 0, th?.height ?? 0, tt, i?.pixelWidth ?? 0, i?.pixelHeight ?? 0,
                         (i?.focalText ?? "-") as NSString, (i?.apertureText ?? "-") as NSString,
                         (i?.exposureText ?? "-") as NSString, (i?.isoText ?? "-") as NSString))
            check(s != nil && s!.histogram != nil, "preview + histogram \(shot.name)")
        }
        if let raw = shots.first(where: { $0.raw != nil && !$0.isPair })?.raw {
            t = Date()
            let img = PreviewEngine.rawDecode(raw, maxPixel: nil)
            print(String(format: "raw decode %@: %dx%d in %.0f ms", raw.lastPathComponent, img?.width ?? 0, img?.height ?? 0, -t.timeIntervalSinceNow * 1000))
        }

        // XMP and organizer on scratch copies.
        let scratch = URL(fileURLWithPath: args.count > 1 ? args[1] : NSTemporaryDirectory() + "pick-selftest")
        try? FileManager.default.removeItem(at: scratch)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let x = scratch.appendingPathComponent("A.xmp")
        let tags = Tags(flag: .pick, rating: 4, label: .green)
        try? XMP.write(tags, to: x)
        check(XMP.read(x) == tags, "xmp roundtrip")
        let rej = Tags(flag: .reject, rating: 3, label: .none)
        try? XMP.write(rej, to: x)
        check(XMP.read(x) == rej, "xmp reject keeps stars")
        // Merge into a Lightroom-style sidecar: develop settings must survive.
        let lr = scratch.appendingPathComponent("B.xmp")
        try? """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
          xmp:Rating="2" crs:Exposure2012="+0.50"><xmp:Label>Blue</xmp:Label></rdf:Description></rdf:RDF></x:xmpmeta>
        """.write(to: lr, atomically: true, encoding: .utf8)
        check(XMP.read(lr) == Tags(flag: .none, rating: 2, label: .blue), "xmp reads Lightroom element form")
        try? XMP.write(Tags(flag: .pick, rating: 5, label: .red), to: lr)
        let merged = (try? String(contentsOf: lr, encoding: .utf8)) ?? ""
        check(merged.contains("Exposure2012=\"+0.50\""), "xmp merge keeps develop settings")
        check(XMP.read(lr) == Tags(flag: .pick, rating: 5, label: .red), "xmp merged values")

        // Organizer: a fake pair + sidecar, copied twice (collision suffix), moved, undone.
        let src = scratch.appendingPathComponent("src", isDirectory: true)
        try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        if let first = shots.first(where: { $0.raw != nil }), let r = first.raw {
            try? FileManager.default.copyItem(at: r, to: src.appendingPathComponent("IMG_1." + r.pathExtension))
            try? Data("jpg".utf8).write(to: src.appendingPathComponent("IMG_1.JPG"))
            try? XMP.write(tags, to: src.appendingPathComponent("IMG_1.xmp"))
            let pair = Catalog.scan(src, recursive: false, pairRawJpeg: true)
            check(pair.count == 1 && pair[0].isPair, "raw+jpg pairing")
            let out = scratch.appendingPathComponent("out", isDirectory: true)
            let r1 = Organizer.run(pair, action: .copy, root: out, template: "Picks/{date}", progress: nil)
            let r2 = Organizer.run(pair, action: .copy, root: out, template: "Picks/{date}", progress: nil)
            check(r1.steps.count == 3 && r1.failures.isEmpty, "copy pair + sidecar (\(r1.steps.map { $0.to.lastPathComponent }))")
            check(r2.steps.allSatisfy { $0.to.lastPathComponent.hasPrefix("IMG_1-1.") }, "collision suffix (\(r2.steps.map { $0.to.lastPathComponent }))")
            print("  → \(r1.steps.first?.to.deletingLastPathComponent().path ?? "-")")
            let m = Organizer.run(pair, action: .move, root: out, template: "Moved", progress: nil)
            check(Catalog.scan(src, recursive: false, pairRawJpeg: true).isEmpty && m.steps.count == 3, "move")
            check(Organizer.undo(m.steps).isEmpty && Catalog.scan(src, recursive: false, pairRawJpeg: true).count == 1, "undo move")
        }
        print(failures == 0 ? "all checks passed" : "\(failures) check(s) failed")
        return failures == 0 ? 0 : 1
    }
}
