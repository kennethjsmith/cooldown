import AppKit
import SwiftUI

/// Opens and closes the detail window. It grows out of the widget (or the menu-bar item) and folds back
/// into it, so it reads as "the widget, bigger", but it's an ordinary window: resizable, full screen
/// (handy on a TV), and it remembers where it was.
final class DetailWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    let hover = DetailHover()
    private var window: DetailWindow?
    private var closingAnimated = false
    /// Where the window grows from and folds back to: the widget if it's showing, else the menu-bar item.
    private let anchor: () -> NSRect?

    init(model: AppModel, anchor: @escaping () -> NSRect?) {
        self.model = model
        self.anchor = anchor
    }

    var isOpen: Bool { window?.isVisible == true }

    /// The widget's click: fold the window away if it's open and in plain view, otherwise bring it up.
    func toggle() {
        if let w = window, w.isVisible, w.isMiniaturized == false, isUnobstructed(w) {
            w.performClose(nil)
        } else {
            show()
        }
    }

    func show() {
        let w = window ?? makeWindow()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        if w.isMiniaturized { w.deminiaturize(nil); return }
        // orderFrontRegardless: in front even if macOS doesn't let the app come forward.
        if w.isVisible { w.makeKeyAndOrderFront(nil); w.orderFrontRegardless(); return }
        guard let from = anchor(), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            w.alphaValue = 1
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
            return
        }
        // Lay the window out invisibly while a stand-in zooms from the widget to where it will be.
        w.alphaValue = 0
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        Zoom.run(from: from, to: w.frame, fadeIn: false) { ghost in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.14
                w.animator().alphaValue = 1
                ghost.animator().alphaValue = 0
            }, completionHandler: { ghost.orderOut(nil) })
        }
    }

    func setFrame(_ r: NSRect) {
        window?.setFrame(r, display: true)
    }

    func close() {
        window?.performClose(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closingAnimated { return true }
        guard let to = anchor(), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !sender.styleMask.contains(.fullScreen) else { return true }
        closingAnimated = true
        let from = sender.frame
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            sender.animator().alphaValue = 0
        })
        Zoom.run(from: from, to: to, fadeIn: true) { [weak self] ghost in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                ghost.animator().alphaValue = 0
            }, completionHandler: { ghost.orderOut(nil) })
            sender.close()
            sender.alphaValue = 1
            self?.closingAnimated = false
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        hover.t = nil
    }

    private func makeWindow() -> DetailWindow {
        let w = DetailWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
        w.title = "Cooldown"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.appearance = NSAppearance(named: .darkAqua)
        // Glass: the desktop shows through, blurred, under a dark tint (see DetailView's background).
        w.isOpaque = false
        w.backgroundColor = .clear
        w.minSize = NSSize(width: 760, height: 460)
        w.collectionBehavior = [.fullScreenPrimary]
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        let host = NSHostingView(rootView: DetailView(hover: hover).environmentObject(model))
        host.sizingOptions = []
        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active  // stays glass when another app is in front
        host.frame = glass.bounds
        host.autoresizingMask = [.width, .height]
        glass.addSubview(host)
        w.contentView = glass
        w.delegate = self
        if !w.setFrameUsingName("CooldownDetail") {
            let screen = (anchor().flatMap { a in NSScreen.screens.first { $0.frame.intersects(a) } } ?? NSScreen.main)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let size = NSSize(width: min(1080, screen.width * 0.8), height: min(640, screen.height * 0.75))
            w.setFrame(NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                              width: size.width, height: size.height), display: false)
        }
        w.setFrameAutosaveName("CooldownDetail")
        return w
    }

    /// True when no other app's window covers any part of `w`.
    private func isUnobstructed(_ w: NSWindow) -> Bool {
        guard NSApp.isActive || w.occlusionState.contains(.visible) else { return false }
        guard let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(w.windowNumber)) as? [[String: Any]],
              let screenHeight = NSScreen.screens.first?.frame.maxY else { return true }
        let mine = w.frame
        let flipped = NSRect(x: mine.minX, y: screenHeight - mine.maxY, width: mine.width, height: mine.height)
        let me = ProcessInfo.processInfo.processIdentifier
        return !above.contains { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return NSRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).intersects(flipped)
        }
    }
}

/// The detail window. Esc closes it (or leaves full screen); ⌘W closes; ⌃⌘F toggles full screen.
final class DetailWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        if styleMask.contains(.fullScreen) { toggleFullScreen(nil) } else { performClose(nil) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.charactersIgnoringModifiers?.lowercased(), mods) {
        case ("w", [.command]): performClose(nil); return true
        case ("f", [.command, .control]): toggleFullScreen(nil); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}

/// A rounded stand-in that flies between two frames, the way a window zooms out of an icon.
enum Zoom {
    static func run(from: NSRect, to: NSRect, fadeIn: Bool, completion: @escaping (NSWindow) -> Void) {
        let ghost = NSWindow(contentRect: from, styleMask: .borderless, backing: .buffered, defer: false)
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.hasShadow = true
        ghost.ignoresMouseEvents = true
        ghost.isReleasedWhenClosed = false
        ghost.level = .floating
        let fill = NSView(frame: NSRect(origin: .zero, size: from.size))
        fill.autoresizingMask = [.width, .height]
        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor(red: 0.07, green: 0.075, blue: 0.085, alpha: 0.97).cgColor
        fill.layer?.cornerRadius = 14
        fill.layer?.borderWidth = 1
        fill.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        ghost.contentView = fill
        ghost.alphaValue = fadeIn ? 0 : 1
        ghost.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)  // quick out, soft landing
            ghost.animator().setFrame(to, display: true)
            if fadeIn { ghost.animator().alphaValue = 1 }
        }, completionHandler: { completion(ghost) })
    }
}
