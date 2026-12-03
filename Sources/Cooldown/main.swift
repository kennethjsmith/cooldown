import AVFoundation
import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    let model = AppModel()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private(set) var widget: WidgetPanel?
    /// The big graph, grown out of the widget (or the menu-bar item when the widget is hidden).
    private(set) lazy var detail = DetailWindowController(model: model) { [weak self] in
        guard let self else { return nil }
        if let w = self.widget, w.isVisible { return w.frame }
        return self.statusItem.button?.window?.frame
    }
    private var settingsWindow: NSWindow?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ note: Notification) {
        AppDelegate.shared = self
        Voice.warmUp()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.imagePosition = .imageLeading
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuView().environmentObject(model))

        model.objectWillChange
            .throttle(for: .milliseconds(200), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
            .store(in: &bag)
        refresh()
    }

    private func refresh() {
        updateStatusItem()
        let prefs = model.prefs
        if prefs.widgetVisible {
            if widget == nil {
                widget = WidgetPanel(model: model)
                widget?.onClick = { [weak self] in self?.detail.toggle() }
            }
            widget?.applyLevel(floats: prefs.widgetFloats)
            widget?.locked = prefs.widgetLocked
            if widget?.isVisible == false { widget?.orderFrontRegardless() }
        } else if widget?.isVisible == true {
            widget?.orderOut(nil)
        }
    }

    /// The app's mark (the cooling curve coming to rest) as a menu-bar template image.
    private static let markImage: NSImage = {
        let image = NSImage(size: NSSize(width: 17, height: 16), flipped: false) { r in
            let m: CGFloat = 15, ox = (r.width - m) / 2, oy = (r.height - m) / 2
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: ox + x * m, y: oy + y * m) }
            let line = NSBezierPath()
            line.move(to: p(0.14, 0.90))
            line.curve(to: p(0.84, 0.20), controlPoint1: p(0.19, 0.34), controlPoint2: p(0.47, 0.21))
            line.lineWidth = 1.9
            line.lineCapStyle = .round
            NSColor.black.setStroke()
            line.stroke()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: p(0.84, 0.20).x - 2.1, y: p(0.84, 0.20).y - 2.1, width: 4.2, height: 4.2)).fill()
            return true
        }
        image.accessibilityDescription = "Cooldown"
        return image
    }()

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let t = model.engine.tempF
        var symbol: String?  // nil: the app's own mark
        var title = ""
        if !model.device.isConnected {
            symbol = "thermometer.medium.slash"
        } else if let t {
            symbol = model.visibleFlash != nil ? "bell.fill" : nil
            title = " " + model.prefs.format(f: t)
        } else if let lost = model.engine.lostSight {
            symbol = "questionmark.circle"
            title = " ~" + model.prefs.format(f: lost.estimate(at: Date()))
        } else {
            symbol = "thermometer.medium"
            title = " LOW"
        }
        let image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: "Cooldown") } ?? Self.markImage
        image.isTemplate = true
        button.image = image
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font])
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    /// `ui popover` / `ui settings <tab>` / `ui close` from the command file (used for screenshots).
    func runUICommand(_ args: [String]) {
        switch args.first {
        case "popover":
            if !popover.isShown { togglePopover() }
        case "settings":
            if let tab = args.dropFirst().first { model.ui.settingsTab = tab }
            showSettings()
        case "session":  // `ui session N`: select the Nth saved session in History
            if let n = args.dropFirst().first.flatMap(Int.init), model.history.sessions.indices.contains(n) {
                model.ui.historySelection = model.history.sessions[n]
            }
        case "where":  // logs the menu-bar item's frame (top-left origin, points), for screenshots
            if let f = statusItem.button?.window?.frame, let screen = NSScreen.screens.first {
                Log.write(String(format: "status item at %.0f,%.0f,%.0f,%.0f", f.minX, screen.frame.maxY - f.maxY, f.width, f.height))
            }
        case "large":  // `ui large on|off`
            model.prefs.widgetLarge = args.dropFirst().first != "off"
        case "detail":  // `ui detail [close|toggle|live|<n>]`; n = saved session (0 = latest)
            switch args.dropFirst().first {
            case "close": detail.close()
            case "toggle": detail.toggle()
            case "live": model.ui.detailIndex = nil; detail.show()
            case let n?: model.ui.detailIndex = Int(n); detail.show()
            case nil: detail.show()
            }
        case "detail-frame":  // `ui detail-frame x y w h` (screen points, bottom-left origin), for screenshots
            let v = args.dropFirst().compactMap { Double($0) }
            if v.count == 4 { detail.setFrame(NSRect(x: v[0], y: v[1], width: v[2], height: v[3])) }
        case "hover":  // `ui hover <seconds>` / `ui hover off`: the detail chart's pointer
            detail.hover.t = args.dropFirst().first.flatMap(Double.init)
            detail.hover.nearNow = args.dropFirst().first == "now"  // `ui hover now`: as if pointing at the live marker
        case "widget-click":  // a synthetic click on the widget (tests the click/drag handling)
            guard let w = widget else { break }
            let p = NSPoint(x: w.frame.width / 2, y: w.frame.height / 2)
            if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0),
               let down = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(up, atStart: false)
                w.sendEvent(down)
            }
        case "close":
            popover.performClose(nil)
            settingsWindow?.close()
            detail.close()
        default:
            Log.write("  unknown ui command")
        }
    }

    func showSettings() {
        popover.performClose(nil)
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView().environmentObject(model)))
            w.title = "Cooldown"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            w.setFrameAutosaveName("CooldownSettings")
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        settingsWindow?.orderFrontRegardless()
    }

    func applicationWillTerminate(_ note: Notification) {
        model.restoreGoBeepsBeforeQuit()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }
}

if CommandLine.arguments.contains("--meme-pack") {
    // Downloads the meme pack without changing any settings, and reports what landed.
    var done = false
    MemePack.download { failed in
        for clip in MemePack.clips {
            let url = MemePack.file(for: clip)
            let player = try? AVAudioPlayer(contentsOf: url)
            print(String(format: "%@ %-20@ %.2fs", failed.contains(clip.name) ? "FAILED" : "ok    ", clip.name as NSString, player?.duration ?? 0))
        }
        done = true
    }
    while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    exit(0)
}

if CommandLine.arguments.contains("--sound-check") {
    exit(SoundCheck.run())
}

if let i = CommandLine.arguments.firstIndex(of: "--replay") {
    exit(Replay.run(Array(CommandLine.arguments[(i + 1)...]) + (CommandLine.arguments.contains("--save") ? ["--save"] : [])))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
