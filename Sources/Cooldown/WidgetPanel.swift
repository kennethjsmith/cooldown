import AppKit
import SwiftUI

/// The desktop widget: a small borderless panel that either floats above windows or sits on the desktop.
final class WidgetPanel: NSPanel {
    init(model: AppModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 240, height: 150),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // Dragging is done in sendEvent: SwiftUI content doesn't count as "window background".
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        // The panel follows the widget's size whenever SwiftUI re-lays it out (e.g. "Large"). Resizing
        // when the setting changes is too early: the view hasn't re-rendered yet, so it kept the old size.
        let host = FittingHostingView(rootView: WidgetView().environmentObject(model))
        host.onIdealSizeChange = { [weak self] in self?.fitToContent() }
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
        setFrameAutosaveName("CooldownWidget")
        if !UserDefaults.standard.bool(forKey: "widgetPlaced") {
            if let screen = NSScreen.main?.visibleFrame {
                setFrameOrigin(NSPoint(x: screen.maxX - 280, y: screen.maxY - 200))
            }
            UserDefaults.standard.set(true, forKey: "widgetPlaced")
        }
        applyLevel(floats: model.prefs.widgetFloats)
        locked = model.prefs.widgetLocked
        fitToContent()
        keepOnScreen()
    }

    /// Resizes the panel to the widget's size (it changes with "Large"), keeping the top-left corner put.
    func fitToContent() {
        guard let size = contentView?.fittingSize, size.width > 0, size.height > 0,
              abs(size.width - frame.width) > 0.5 || abs(size.height - frame.height) > 0.5 else { return }
        setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
        keepOnScreen()
    }

    override var canBecomeKey: Bool { true }

    /// When true the widget can't be dragged (right-click still works).
    var locked = false {
        didSet { isMovable = !locked }
    }

    /// A click (not a drag) on the widget.
    var onClick: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        // Left button: a drag anywhere moves the widget (unless locked), a click opens the detail window.
        // Control-click is a right-click.
        if event.type == .leftMouseDown, !event.modifierFlags.contains(.control) {
            trackClickOrDrag()
            return
        }
        super.sendEvent(event)
    }

    private func trackClickOrDrag() {
        let start = NSEvent.mouseLocation
        let origin = frame.origin
        var moved = false
        while let e = nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true),
              e.type != .leftMouseUp {
            let p = NSEvent.mouseLocation
            let dx = p.x - start.x, dy = p.y - start.y
            if !moved, hypot(dx, dy) < 4 { continue }  // a little wobble is still a click
            moved = true
            guard !locked else { continue }
            var o = NSPoint(x: origin.x + dx, y: origin.y + dy)
            if let top = NSScreen.screens.first(where: { $0.frame.contains(p) })?.visibleFrame.maxY {
                o.y = min(o.y, top - frame.height)  // not under the menu bar
            }
            setFrameOrigin(o)
        }
        if moved { keepOnScreen() } else { onClick?() }
    }

    func applyLevel(floats: Bool) {
        level = floats ? .floating : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    }

    func resetPosition() {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        setFrameOrigin(NSPoint(x: screen.maxX - frame.width - 40, y: screen.maxY - frame.height - 50))
    }

    /// Pulls the widget back if it's been dragged (or a display unplugged) so that less than 40 pt shows.
    private func keepOnScreen() {
        let screens = NSScreen.screens.map(\.visibleFrame)
        if screens.contains(where: { $0.intersection(frame).width >= 40 && $0.intersection(frame).height >= 40 }) { return }
        guard let target = screens.min(by: { distance($0, frame) < distance($1, frame) }) ?? NSScreen.main?.visibleFrame else { return }
        var o = frame.origin
        o.x = min(max(o.x, target.minX), target.maxX - frame.width)
        o.y = min(max(o.y, target.minY), target.maxY - frame.height)
        setFrameOrigin(o)
    }

    private func distance(_ a: NSRect, _ b: NSRect) -> CGFloat {
        hypot(a.midX - b.midX, a.midY - b.midY)
    }
}

struct WidgetView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var hovering = WidgetHover()
    /// `--still`: no digit animation (for screenshots).
    static let still = CommandLine.arguments.contains("--still")

    private var large: Bool { model.prefs.widgetLarge }
    private var width: CGFloat { large ? 320 : 240 }

    var body: some View {
        let t = model.engine.tempF
        let zone = model.zone(forF: t)
        let flash = model.visibleFlash
        VStack(alignment: .leading, spacing: large ? 6 : 4) {
            HStack(spacing: 6) {
                Circle().fill(model.device.isConnected ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(model.device.isConnected ? "Dab Rite GO" : "Not connected")
                    .font(.system(size: large ? 12 : 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                if model.prefs.widgetLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: large ? 9 : 8))
                        .foregroundStyle(.tertiary)
                        .help("Position locked. Right-click to unlock.")
                }
                Spacer()
                if let flash, let label = model.flashLabel {
                    chip(label,
                         flash.alert == .ready ? AppModel.Zone.ready.color : AppModel.Zone.dunk.color)
                } else if t != nil {
                    chip(zone.label.uppercased(), zone.color)
                } else if model.engine.lostSight != nil {
                    chip("OUT OF VIEW", .orange, symbol: "eye.slash.fill")
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(bigText(t))
                    .font(.system(size: large ? 64 : 46, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(t == nil ? Color.secondary : zone.color)
                    .contentTransition(.numericText())
                    .animation(Self.still ? nil : .easeOut(duration: 0.25), value: t.map { Int($0) })
                if t != nil {
                    Text(model.prefs.showCelsius ? "C" : "F")
                        .font(.system(size: large ? 22 : 17, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
            Text(subtitle(t))
                .font(.system(size: large ? 13 : 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Sparkline(trace: model.engine.trace, dab: Double(model.prefs.dabTargetF), dunk: Double(model.prefs.dunkTargetF))
                .frame(height: large ? 44 : 30)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: large ? 10 : 8.5, weight: .semibold))
                        .padding(large ? 4 : 3)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                        .foregroundStyle(.secondary)
                        .opacity(hovering.on ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: hovering.on)
                }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: width, alignment: .leading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.35))
                if let flash {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill((flash.alert == .ready ? AppModel.Zone.ready.color : AppModel.Zone.dunk.color).opacity(model.ui.pulse ? 0.45 : 0.12))
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(flash.map { $0.alert == .ready ? AppModel.Zone.ready.color : AppModel.Zone.dunk.color } ?? Color.white.opacity(0.12),
                              lineWidth: flash == nil ? 1 : 2.5)
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: flash?.until) { _, new in
            guard new != nil else { model.ui.pulse = false; return }
            withAnimation(.easeInOut(duration: 0.45).repeatCount(14, autoreverses: true)) { model.ui.pulse.toggle() }
        }
        .onHover { hovering.on = $0 }
        .help("Click for the detail view. Drag to move.")
        .contextMenu {
            Button("Open Detail View") { AppDelegate.shared?.detail.show() }
            Divider()
            Toggle("Float Above Windows", isOn: $model.prefs.widgetFloats)
            Toggle("Large", isOn: $model.prefs.widgetLarge)
            Toggle("Lock Position", isOn: $model.prefs.widgetLocked)
            Divider()
            Button("Settings…") { AppDelegate.shared?.showSettings() }
            Button("Hide Widget") { model.prefs.widgetVisible = false }
        }
    }

    private func chip(_ text: String, _ color: Color, symbol: String? = nil) -> some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
            .font(.system(size: large ? 11 : 9.5, weight: .bold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.22)))
            .foregroundStyle(color)
    }

    private func bigText(_ t: Double?) -> String {
        guard let t else {
            if let lost = model.engine.lostSight { return "~" + model.prefs.format(f: lost.estimate(at: Date())) }
            return model.device.isConnected ? "LOW" : "—"
        }
        let v = model.prefs.showCelsius ? Temp.c(fromF: t) : t
        return "\(Int(v.rounded()))°"
    }

    private func subtitle(_ t: Double?) -> String {
        switch model.device.status {
        case .connected: break
        case .bluetoothOff: return "Bluetooth is off"
        case .unauthorized: return "Allow Bluetooth in System Settings"
        case .connecting: return "Connecting…"
        default: return "Click the GO's left button 5×"
        }
        guard t != nil else { return model.engine.lostSight != nil ? "Estimating — aim back at the quartz" : "Aim at the quartz" }
        if let eta = model.engine.eta, eta >= 1, let target = model.engine.etaTargetF {
            let what = target == Double(model.prefs.dabTargetF) ? "dab" : (target == Double(model.prefs.dunkTargetF) ? "dunk" : "reminder")
            return "\(what) at \(model.prefs.format(f: target)) in ~\(formatETA(eta))"
        }
        let dab = model.prefs.format(f: Double(model.prefs.dabTargetF)), dunk = model.prefs.format(f: Double(model.prefs.dunkTargetF))
        return "dab \(dab) · dunk \(dunk)"
    }
}

/// A hosting view that says when its SwiftUI content wants a different size.
final class FittingHostingView<Content: View>: NSHostingView<Content> {
    var onIdealSizeChange: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in self?.onIdealSizeChange?() }
    }
}

final class WidgetHover: ObservableObject {
    @Published var on = false
}

func formatETA(_ s: TimeInterval) -> String {
    let n = Int(s.rounded())
    return n < 60 ? "\(n)s" : String(format: "%d:%02d", n / 60, n % 60)
}

/// Last few minutes of readings with dashed guides at the dab and dunk targets.
struct Sparkline: View {
    var trace: [(date: Date, f: Double)]
    var dab: Double
    var dunk: Double

    var body: some View {
        Canvas { ctx, size in
            let now = Date()
            let span: TimeInterval = 180
            let lo = min(dunk - 40, trace.map(\.f).min() ?? dunk)
            let hi = max(dab + 80, trace.map(\.f).max() ?? dab)
            func y(_ f: Double) -> CGFloat { size.height * CGFloat(1 - (f - lo) / max(1, hi - lo)) }
            func x(_ d: Date) -> CGFloat { size.width * CGFloat(1 - now.timeIntervalSince(d) / span) }

            for (value, color) in [(dab, AppModel.Zone.ready.color), (dunk, AppModel.Zone.dunk.color)] {
                var guide = Path()
                guide.move(to: CGPoint(x: 0, y: y(value)))
                guide.addLine(to: CGPoint(x: size.width, y: y(value)))
                ctx.stroke(guide, with: .color(color.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            let pts = trace.filter { now.timeIntervalSince($0.date) <= span }
            guard pts.count > 1 else { return }
            var path = Path()
            var started = false
            var prev: Date?
            for p in pts {
                let pt = CGPoint(x: x(p.date), y: y(p.f))
                if !started || (prev.map { p.date.timeIntervalSince($0) > 5 } ?? false) {
                    path.move(to: pt); started = true
                } else {
                    path.addLine(to: pt)
                }
                prev = p.date
            }
            ctx.stroke(path, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
    }
}
