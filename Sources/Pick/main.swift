import AppKit
import PickCore
import SwiftUI

struct PickApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var session = Session.shared

    var body: some Scene {
        Window("Pick", id: "main") {
            ContentView()
                // No scroll bars anywhere.
                .scrollIndicators(.never)
                // Studio Matte: always dark, never the system blue, no focus ring.
                .preferredColorScheme(.dark)
                .tint(.white)
                .focusEffectDisabled()
        }
        .defaultSize(width: 1200, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { Intake.chooseFolder() }.keyboardShortcut("o")
            }
            // Undo/redo of tagging and batch actions (Session's own UndoManager).
            CommandGroup(replacing: .undoRedo) {
                UndoButtons()
            }
            CommandMenu("Photo") {
                // Keys 6–9 set the labels (handled by the photo view, not here: a menu key
                // equivalent without ⌘ would also fire while typing in a text field).
                ForEach(ColorLabel.allCases.dropFirst(), id: \.self) { l in
                    Button("\(l.xmpName!) Label") { Session.shared.toggleLabel(l) }
                }
                Divider()
                Button("Full Screen") { Session.shared.toggleFullScreen() }
                Divider()
                Button("Next Photo") { Session.shared.step(1) }
                Button("Previous Photo") { Session.shared.step(-1) }
                Divider()
                Text("P Pick · X Reject · U Unflag · 1-5 Stars · 0 No Stars · 6-9 Labels · Z Zoom · F Full Screen")
            }
            CommandGroup(after: .sidebar) {
                Toggle("Show Filmstrip", isOn: Binding(get: { settings.showFilmstrip }, set: { if $0 != settings.showFilmstrip { Strip.toggle() } }))
                Toggle("Gallery", isOn: Binding(get: { Session.shared.gallery }, set: { Session.shared.setGallery($0) }))
                    .keyboardShortcut("g", modifiers: [.command])
                Button("Larger Thumbnails") { Grid.zoomIn() }.keyboardShortcut("+", modifiers: .command)
                    .disabled(!session.gallery || settings.gridSize >= WallView.sizes.count - 1)
                Button("Smaller Thumbnails") { Grid.zoomOut() }.keyboardShortcut("-", modifiers: .command)
                    .disabled(!session.gallery || settings.gridSize <= 0)
                Divider()
                Button("Statistics") { StatsModel.shared.isShown.toggle() }.keyboardShortcut("i", modifiers: .command)
                    .disabled(session.shots.isEmpty)
            }
            CommandGroup(replacing: .help) {}
        }

        // Pick › Settings… (⌘,)
        Settings {
            SettingsView()
                .preferredColorScheme(.dark)
                .tint(.white)
                .focusEffectDisabled()
        }
    }
}

struct UndoButtons: View {
    // Redrawn only when the undo stack changes (Session bumps undoVersion), never on run-loop
    // checkpoints: those fire every pass and would keep SwiftUI updating forever.
    @ObservedObject private var session = Session.shared

    var body: some View {
        let um = session.undoManager
        let _ = session.undoVersion
        Button(um.canUndo ? "Undo \(um.undoActionName)" : "Undo") { um.undo() }
            .keyboardShortcut("z").disabled(!um.canUndo)
        Button(um.canRedo ? "Redo \(um.redoActionName)" : "Redo") { um.redo() }
            .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!um.canRedo)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            Snapshots.startIfRequested()
            TestHooks.start()
        }
    }

    /// Folders or photos dropped on the Dock icon or opened with "Open With › Pick".
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { if let u = urls.first { Session.shared.open(u) } }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Sheets, the popover, alerts, menus and open panels follow the one dark theme.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Session.shared.fullScreenChanged(true) }
        }
        nc.addObserver(forName: NSWindow.willExitFullScreenNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Session.shared.fullScreenChanged(false) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Session.shared.flushPending() }
    }
}

/// Development hooks: PICK_OPEN=<folder> opens it at launch; PICK_KEYS="right,p,3,z,…" then
/// presses those culling keys, one every PICK_KEY_INTERVAL seconds (default 0.5); "undo"/"redo"
/// and "label1"…"label5" are accepted too. PICK_TIMING=<file> logs key-to-screen times.
/// PICK_STATS=1 opens the statistics.
@MainActor
enum TestHooks {
    static func start() {
        let env = ProcessInfo.processInfo.environment
        if let p = env["PICK_OPEN"] { Session.shared.open(URL(fileURLWithPath: p)) }
        // PICK_STATS=1: open the statistics once the folder is listed.
        if env["PICK_STATS"] != nil {
            Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { t in
                MainActor.assumeIsolated {
                    guard !Session.shared.shots.isEmpty else { return }
                    t.invalidate()
                    StatsModel.shared.isShown = true
                }
            }
        }
        guard let keys = env["PICK_KEYS"]?.split(separator: ",").map(String.init), !keys.isEmpty else { return }
        let interval = Double(env["PICK_KEY_INTERVAL"] ?? "") ?? 0.5
        var i = 0
        Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { t in
            MainActor.assumeIsolated {
                guard i < keys.count else { t.invalidate(); return }
                let k = keys[i]; i += 1
                let s = Session.shared
                switch k {
                case "undo": s.undoManager.undo()
                case "redo": s.undoManager.redo()
                case "wait": break
                case "gallery": s.setGallery(!s.gallery)
                case "strip":
                    Strip.toggle()
                    if env["PICK_DEBUG"] != nil {
                        var hs: [String] = []
                        for k in 0...14 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + Double(k) * 0.02) {
                                hs.append(String(format: "%.0f", s.canvas?.bounds.height ?? -1))
                                if k == 14 { print("photo height while the strip slides (20 ms): " + hs.joined(separator: " ")) }
                            }
                        }
                    }
                case let h where h.hasPrefix("striph"):
                    if let v = Double(h.dropFirst(6)) { AppSettings.shared.filmstripHeight = v }
                    if env["PICK_STRIPLOG"] != nil {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            if let o = s.filmstrip?.selectedOnScreen { print(String(format: "height %@: selected at x %.1f, width %.0f", String(h.dropFirst(6)), o.x, o.width)) }
                        }
                    }
                case let c where c.hasPrefix("stripclick"):
                    if let n = Int(c.dropFirst(10)), let f = s.filmstrip {
                        f.testClick(n)
                        if env["PICK_DEBUG"] != nil {
                            var xs: [String] = []
                            for k in 0...12 {
                                DispatchQueue.main.asyncAfter(deadline: .now() + Double(k) * 0.025) {
                                    xs.append(String(format: "%.0f", s.filmstrip?.scrollX ?? -1))
                                    if k == 12 { print("strip glide (25 ms): " + xs.joined(separator: " ")) }
                                }
                            }
                        }
                    }
                case "down": if let w = s.wall { s.step(w.columns) }
                case "up": if let w = s.wall { s.step(-w.columns) }
                case "cardall": if let l = s.cardChoice { s.openCardFolder(l.dcim) }
                case let c where c.hasPrefix("card"): if let l = s.cardChoice, let n = Int(c.dropFirst(4)), l.folders.indices.contains(n) { s.openCardFolder(l.folders[n].url) }
                case "grid+": Grid.zoomIn()
                case "grid-": Grid.zoomOut()
                case "open": s.openSingle(s.position)
                case "click":   // what a click does, at the centre
                    s.toggleZoom()
                    if env["PICK_DEBUG"] != nil {
                        var widths: [String] = []
                        for n in 0...10 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + Double(n) * 0.025) {
                                widths.append(String(format: "%.0f", s.canvas?.shownFrame.width ?? 0))
                                if n == 10 { print("click frames (25 ms): " + widths.joined(separator: " ")) }
                            }
                        }
                    }
                case "middle":   // a middle-button click at the centre of the photo, as the system sends it
                    if let c = s.canvas, let w = c.window {
                        let inWin = c.convert(CGPoint(x: c.bounds.midX, y: c.bounds.midY), to: nil)
                        let onScreen = w.convertPoint(toScreen: inWin)
                        let h = NSScreen.screens.first?.frame.height ?? 0
                        let p = CGPoint(x: onScreen.x, y: h - onScreen.y)     // CG: top-left origin
                        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
                            if let cg = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .center),
                               let ev = NSEvent(cgEvent: cg) {
                                type == .otherMouseDown ? c.otherMouseDown(with: ev) : c.otherMouseUp(with: ev)
                            }
                        }
                    }
                case let w where w.hasPrefix("scroll"):   // scroll[shift|cmd][up|down]: one real mouse-wheel notch
                    if let c = s.canvas, let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                                          wheel1: w.hasSuffix("up") ? 1 : -1, wheel2: 0, wheel3: 0) {
                        if w.contains("shift") { cg.flags = .maskShift } else if w.contains("cmd") { cg.flags = .maskCommand }
                        if let ev = NSEvent(cgEvent: cg) { c.scrollWheel(with: ev) }
                        print(String(format: "  frame origin %.0f,%.0f width %.0f", c.shownFrame.minX, c.shownFrame.minY, c.shownFrame.width))
                    }
                case "wheel+": s.canvas?.testWheel(up: true)
                case "wheel-": s.canvas?.testWheel(up: false)
                case let z where z.hasPrefix("zoom"): if let v = Double(z.dropFirst(4)) { s.canvas?.setZoom(CGFloat(v) / 100, at: nil) }
                case "cursor": if let c = s.canvas { print(c.cursorReport) }
                case "quit": NSApp.terminate(nil)
                case let l where l.hasPrefix("label"): if let n = Int(l.dropFirst(5)), let c = ColorLabel(rawValue: n) { s.toggleLabel(c) }
                default: if !s.gallery, let c = s.canvas { c.handle(k) } else { s.handleKey(k) }
                }
                if env["PICK_STRIPLOG"] != nil, let f = s.filmstrip { print(String(format: "strip x %.0f at photo %d", f.scrollX, s.position + 1)) }
                if env["PICK_DEBUG"] != nil, let c = s.current {
                    let t = s.tags(c)
                    print("\(k)\t\(c.name)\t\(t.flag) \(t.rating) \(t.label)\tzoom=\(s.zoom.map { String(format: "%.2f", $0) } ?? "fit") gallery=\(s.gallery)\tundo=\(s.undoManager.canUndo) redo=\(s.undoManager.canRedo) level=\(s.undoManager.groupingLevel)")
                }
            }
        }
    }
}

if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--card" {
    // Prints how Pick reads a memory card (read only).
    guard let l = CardLayout.read(URL(fileURLWithPath: CommandLine.arguments[2])) else { print("not a card"); exit(1) }
    print("\(l.name): \(l.brand ?? "-"), \(l.folders.count) folders, \(l.total) photos")
    for f in l.folders { print("  \(f.name)\t\(f.brand ?? "-")\t\(f.count)\t\(f.first.map { "\($0)" } ?? "-") … \(f.last.map { "\($0)" } ?? "-")") }
    exit(0)
}
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--selftest" {
    exit(SelfTest.run(Array(CommandLine.arguments.dropFirst(2))))
} else {
    PickApp.main()
}
