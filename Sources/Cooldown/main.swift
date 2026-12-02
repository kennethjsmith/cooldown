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
            if widget == nil { widget = WidgetPanel(model: model) }
            widget?.applyLevel(floats: prefs.widgetFloats)
            widget?.fitToContent()
            widget?.locked = prefs.widgetLocked
            if widget?.isVisible == false { widget?.orderFrontRegardless() }
        } else if widget?.isVisible == true {
            widget?.orderOut(nil)
        }
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let t = model.engine.tempF
        let symbol: String
        var title = ""
        if !model.device.isConnected {
            symbol = "thermometer.medium.slash"
        } else if let t {
            symbol = model.flash != nil ? "bell.fill" : "flame.fill"
            title = " " + model.prefs.format(f: t)
        } else {
            symbol = "thermometer.medium"
            title = " LOW"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Cooldown")
        image?.isTemplate = true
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
        case "close":
            popover.performClose(nil)
            settingsWindow?.close()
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
