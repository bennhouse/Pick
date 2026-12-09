import AppKit
import SwiftUI

enum HistogramMode: String, CaseIterable { case rgb, luminance }
enum SortOrder: String, CaseIterable { case name, captureTime }

/// Pick's settings, saved in UserDefaults as they change.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var autoAdvance: Bool { didSet { save("autoAdvance", autoAdvance) } }
    @Published var pairRawJpeg: Bool { didSet { save("pairRawJpeg", pairRawJpeg) } }
    @Published var writeXMP: Bool { didSet { save("writeXMP", writeXMP) } }
    @Published var includeSubfolders: Bool { didSet { save("includeSubfolders", includeSubfolders) } }
    @Published var nativeRawZoom: Bool { didSet { save("nativeRawZoom", nativeRawZoom) } }
    @Published var cacheRadius: Int { didSet { save("cacheRadius", cacheRadius) } }
    @Published var histogram: HistogramMode { didSet { save("histogram", histogram.rawValue) } }
    @Published var sort: SortOrder { didSet { save("sort", sort.rawValue) } }
    /// Zoom a click (or Z) goes to: the last one reached with the wheel or a pinch (1 = 100 %).
    @Published var clickZoom: Double { didSet { save("clickZoom", clickZoom) } }
    /// Gallery cell size: an index into WallView.sizes.
    @Published var gridSize: Int { didSet { save("gridSize", gridSize) } }
    @Published var showFilmstrip: Bool { didSet { save("showFilmstrip", showFilmstrip) } }
    /// Filmstrip height in points, set by dragging its top edge (50–150 % of the default).
    @Published var filmstripHeight: Double { didSet { save("filmstripHeight", filmstripHeight) } }
    @Published var organizeTemplate: String { didSet { save("organizeTemplate", organizeTemplate) } }
    /// Tone behind the photo, chosen from the viewer's right-click menu; nil = the matte well (0.06).
    @Published var viewerTone: ViewerTone? { didSet { save("viewerTone", viewerTone?.rawValue ?? "") } }

    private init() {
        let d = UserDefaults.standard
        func b(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }
        autoAdvance = b("autoAdvance", false)
        pairRawJpeg = b("pairRawJpeg", true)
        writeXMP = b("writeXMP", false)
        includeSubfolders = b("includeSubfolders", false)
        nativeRawZoom = b("nativeRawZoom", true)
        cacheRadius = d.object(forKey: "cacheRadius") as? Int ?? 3
        histogram = HistogramMode(rawValue: d.string(forKey: "histogram") ?? "") ?? .rgb
        sort = SortOrder(rawValue: d.string(forKey: "sort") ?? "") ?? .name
        gridSize = d.object(forKey: "gridSize") as? Int ?? 2
        clickZoom = d.object(forKey: "clickZoom") as? Double ?? 1
        showFilmstrip = b("showFilmstrip", true)
        filmstripHeight = min(FilmstripView.maxHeight, max(FilmstripView.minHeight, d.object(forKey: "filmstripHeight") as? Double ?? FilmstripView.height))
        organizeTemplate = d.string(forKey: "organizeTemplate") ?? "Picks/{date}"
        viewerTone = ViewerTone(rawValue: d.string(forKey: "viewerTone") ?? "")
    }

    private func save(_ key: String, _ value: Any) { UserDefaults.standard.set(value, forKey: key) }
}

/// Pick › Settings… (⌘,): a window of its own, as in the other apps of the suite.
struct SettingsView: View {
    @ObservedObject private var s = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            row("Advance after flag or rating", "Moves to the next photo after P, X, U or a star rating.", $s.autoAdvance)
            row("Treat RAW + JPG as one photo", "Files sharing a base name are culled, moved and trashed together.", $s.pairRawJpeg)
            row("Write XMP sidecars", "Saves flag, rating and label in a .xmp file next to each photo (Lightroom, Capture One). Photos are never modified.", $s.writeXMP)
            row("Include subfolders", "Reads photos in subfolders too. Memory cards (DCIM) are always read in full.", $s.includeSubfolders)
            row("True 1:1 zoom for RAW", "When a RAW holds only a small preview, zoom decodes the RAW itself for the current photo.", $s.nativeRawZoom)
            Hairline()
            picker("Sort by", $s.sort, [(.name, "File Name"), (.captureTime, "Capture Time")])
            picker("Histogram", $s.histogram, [(.rgb, "RGB"), (.luminance, "Luminance")])
            picker("Photos kept ready", $s.cacheRadius, [(2, "2 on each side"), (3, "3 on each side")])
        }
        .padding(Layout.gutter)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.window)
    }

    private func row(_ title: String, _ detail: String, _ value: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: TypeScale.body)).tone(.strong)
                Text(detail).font(.system(size: TypeScale.small)).tone(.quiet).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: value).labelsHidden().toggleStyle(MatteSwitchStyle())
                .accessibilityLabel(title)
        }
    }

    private func picker<T: Hashable>(_ title: String, _ value: Binding<T>, _ options: [(T, String)]) -> some View {
        HStack {
            Text(title).font(.system(size: TypeScale.body)).tone(.strong).frame(maxWidth: .infinity, alignment: .leading)
            MattePopup(selection: value, options: options)
                .accessibilityLabel(title)
        }
    }
}
