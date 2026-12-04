import Combine
import Foundation
import SwiftUI

final class ViewState: ObservableObject {
    @Published var draft: DeviceSettings?
    @Published var deviceMessage: String?
    @Published var settingsTab = "alerts"
    @Published var memePackStatus: String?
    @Published var historySelection: DabSession?
    @Published var pulse = false
    /// Detail window: which saved session is shown (nil = the live one, or the latest if none is live).
    @Published var detailIndex: Int?
    /// Detail window: seconds into the session under the pointer.
    @Published var detailHoverT: Double?
}

/// Wires the device, the alert engine, history and prefs together.
final class AppModel: ObservableObject {
    var prefs = Prefs.shared
    /// Transient view state (SwiftUI's @State macro isn't available without full Xcode).
    var ui = ViewState()
    let device = DeviceManager()
    let engine: AlertEngine
    /// Demo mode keeps its own history in memory and never sees the real one.
    let history = History(loadFromDisk: !DeviceManager.demoRequested)

    /// Set when an alert fires; the widget and menu flash until this time.
    @Published private(set) var flash: (alert: AlertEngine.Alert, until: Date, isTest: Bool)?

    private var bag = Set<AnyCancellable>()
    private var tick: Timer?
    private var syncedThisConnection = false
    private var lastDeviceWrite: Date?
    private var gaveUpQuieting = false
    private let quietedKey = "goBeepQuietedByApp"
    /// Cooldown turned the GO's Sound Alerts off and owes it a "back on". Persisted, so it's honoured
    /// even if the GO switched itself off (or the app quit) mid-dab.
    private var quietedByApp: Bool {
        get { UserDefaults.standard.bool(forKey: quietedKey) }
        set { UserDefaults.standard.set(newValue, forKey: quietedKey) }
    }
    private var pendingSync: DispatchWorkItem?

    init() {
        engine = AlertEngine(prefs: prefs)

        device.onSample = { [weak self] date, c in
            guard let self else { return }
            self.engine.ingest(date, celsius: c)
            // LOW: the quartz has left the GO's view, so "dunk now" is over. Dropped for good (not just hidden),
            // so a stray reading on the way out can't bring it back.
            if c == nil, let f = self.flash, !f.isTest, f.alert != .ready { self.flash = nil }
            self.history.ingest(date, f: self.engine.tempF, prefs: self.prefs)
        }
        device.onDemoRestart = { [weak self] in self?.history.finish() }
        device.onLinkLost = { [weak self] in
            guard let self else { return }
            self.engine.linkLost()
            self.history.ingest(Date(), f: nil, prefs: self.prefs)
        }
        engine.onAlert = { [weak self] alert in self?.alert(alert) }
        engine.onCue = { [weak self] alert, date in
            guard let self else { return }
            self.history.mark(alert, at: date, f: self.engine.tempF)
            // The quartz is off (or went cold in place): "dunk now" is over, whatever is left of its 8 seconds.
            if alert == .takenOff || alert == .cooledToLow, let f = self.flash, !f.isTest, f.alert != .ready { self.flash = nil }
        }
        // Runs after the command that produced these settings has finished (so the link isn't busy).
        device.onSettings = { [weak self] _ in DispatchQueue.main.async { self?.reconcileDevice() } }

        // Re-publish child changes so SwiftUI views observing the model refresh.
        for p in [device.objectWillChange.eraseToAnyPublisher(), engine.objectWillChange.eraseToAnyPublisher(),
                  history.objectWillChange.eraseToAnyPublisher(), prefs.objectWillChange.eraseToAnyPublisher(),
                  ui.objectWillChange.eraseToAnyPublisher()] {
            p.receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        }
        device.$status.removeDuplicates().sink { [weak self] s in
            if s != .connected {
                self?.syncedThisConnection = false
                self?.gaveUpQuieting = false
            }
        }.store(in: &bag)
        // A headset switched off can't be heard, which changes whether the GO should beep.
        HeadsetLink.shared.onChange = { [weak self] in self?.reconcileDevice() }
        HeadsetLink.shared.start()
        // A dab starting or finishing changes whether the GO should beep.
        engine.$cycleActive.removeDuplicates().dropFirst().sink { [weak self] active in
            Log.write("dab \(active ? "started" : "over")")
            if active { self?.ui.detailIndex = nil }  // a new dab: the detail window goes live
            DispatchQueue.main.async { self?.reconcileDevice() }
        }.store(in: &bag)
        // Targets edited -> reset the alert cycle and (debounced) push them to the GO.
        prefs.$dabTargetF.combineLatest(prefs.$dunkTargetF, prefs.$reminderTargetF).dropFirst()
            .debounce(for: .seconds(1.2), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.engine.resetCycle()
                self?.syncedThisConnection = false
                self?.reconcileDevice()
            }.store(in: &bag)

        updateReferenceCurve()
        history.$sessions.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateReferenceCurve() }
        }.store(in: &bag)
        prefs.$dunkTargetF.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateReferenceCurve() }
        }.store(in: &bag)

        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.history.tick(Date())
            self?.pollCommands()
            self?.reconcileDevice()  // cheap when nothing needs changing; catches mute/volume changes
        }

        if DeviceManager.demoRequested, let csv = Bundle.main.url(forResource: "demo-session", withExtension: "csv") {
            // `--demo [seconds]`: play the bundled recording, optionally starting that far in.
            let args = CommandLine.arguments
            let skip = args.firstIndex(of: "--demo").flatMap { i in args.indices.contains(i + 1) ? Double(args[i + 1]) : nil } ?? 0
            if let previous = History.demoPrevious(csv: csv, prefs: prefs) { history.seed(previous) }
            DispatchQueue.main.async { self.device.startDemo(csv: csv, skip: skip) }
        }
    }

    /// The session the countdown learns from (see `isSmoothCooldown`).
    @Published private(set) var referenceSession: DabSession?

    /// The most recent session that cooled all the way to the dunk target drives the countdown.
    private func updateReferenceCurve() {
        let s = history.sessions.first { isSmoothCooldown($0) }
        referenceSession = s
        engine.referenceCurve = s?.samples.map { ($0.t, $0.f) } ?? []
    }

    /// Cooled smoothly in front of the GO from above the dab temp to the dunk temp. Sessions where the GO
    /// was pointed away part-way (sudden drops) would make the countdown far too short.
    func isSmoothCooldown(_ s: DabSession) -> Bool {
        let dunk = Double(prefs.dunkTargetF)
        guard let peakIndex = s.samples.indices.max(by: { s.samples[$0].f < s.samples[$1].f }),
              s.samples[peakIndex].f >= Double(prefs.dabTargetF),
              let end = s.samples[peakIndex...].firstIndex(where: { $0.f <= dunk }) else { return false }
        let cooling = s.samples[peakIndex...end]
        let smooth = zip(cooling, cooling.dropFirst()).allSatisfy { a, b in
            (a.f - b.f) <= max(25, 8 * (b.t - a.t))  // real cooling stays under ~6 °F/s (one-off ~20° sensor steps happen)
        }
        let dabAt = cooling.first { $0.f <= Double(prefs.dabTargetF) }?.t ?? cooling.first!.t
        return smooth && s.samples[end].t - dabAt >= 60
    }

    func alert(_ a: AlertEngine.Alert) {
        guard !device.demoPreloading else { return }
        let played = Chime.shared.play(a, prefs: prefs)
        Log.write("ALERT \(a.rawValue) at \(engine.tempF.map { "\(Int($0.rounded()))°F" } ?? "LOW"): \(played)")
        guard a == .ready || a == .dunk || a == .reminder else { return }  // reactions don't flash the widget
        flash = (a, Date().addingTimeInterval(8), false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.1) { [weak self] in
            if let f = self?.flash, f.until <= Date() { self?.flash = nil }
        }
    }

    /// The flash as the widget, menu bar and detail view show it. "Dab now" only holds inside the dab band: a
    /// fast cooldown drops out of it before the 8 seconds are up, and the flash ends there. ("Dunk now" ends when
    /// the reading goes LOW, where readings arrive. Tests always show.)
    var visibleFlash: (alert: AlertEngine.Alert, until: Date, isTest: Bool)? {
        guard let flash else { return nil }
        if flash.alert == .ready, !flash.isTest {
            let z = zone(forF: engine.tempF)
            if z == .cooling || z == .dunk { return nil }
        }
        return flash
    }

    /// The status pill's wording while a cue is flashing.
    var flashLabel: String? { visibleFlash.map { $0.alert == .ready ? "DAB NOW" : "DUNK NOW" } }

    /// Plays an alert as a test (sound + flash), without touching history.
    func test(_ a: AlertEngine.Alert) {
        Chime.shared.play(a, prefs: prefs)
        flash = (a, Date().addingTimeInterval(4), true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.1) { [weak self] in
            if let f = self?.flash, f.until <= Date() { self?.flash = nil }
        }
    }

    // MARK: Device sync

    /// The GO's own beeps use its active preset and its Dunk preset, so keep AP and Dunk equal to the
    /// Mac's targets, in the unit the GO stores presets in (its screen unit).
    func targetsAppliedTo(_ s: DeviceSettings) -> DeviceSettings {
        var n = s
        func unit(_ f: Int) -> Int { s.fahrenheitFlag ? f : Int(Temp.c(fromF: Double(f)).rounded()) }
        n.ap = unit(prefs.dabTargetF)
        n.dunk = unit(prefs.dunkTargetF)
        return n
    }

    /// Whether the Mac will be heard announcing this dab: an alert sound is on and an alert output isn't muted
    /// (or a headset that's switched off).
    var macAlertsAudible: Bool {
        (prefs.readyAlert || prefs.dunkAlert)
            && AudioOutputs.shared.resolve(prefs.alertOutputs).contains { !AudioOutputs.isSilent($0) }
    }

    /// Brings the GO's settings in line with what the Mac wants, writing only when something differs:
    /// - once per connection: AP and Dunk = the Mac's targets, with AP selected (the right button only
    ///   cycles Low/Medium/High, so a press leaves AP);
    /// - while a dab the Mac is announcing is in progress: the GO's own Sound Alerts off, so the two don't
    ///   layer; back on as soon as the dab is over (taken off, cooled to LOW, or 90 s without readings).
    ///   A mute you set on the GO itself (hold the right button 3 s) is left alone.
    private func reconcileDevice() {
        guard device.isConnected, !device.busy, let s = device.settings else { return }
        if let last = lastDeviceWrite, Date().timeIntervalSince(last) < 3 { return }
        var wanted = s
        var why: [String] = []
        var quieting = false, restoring = false

        let firstThisConnection = !syncedThisConnection
        if firstThisConnection, prefs.syncTargetsToDevice {
            wanted = targetsAppliedTo(wanted)
            wanted.activePreset = .ap
        }

        let quiet = prefs.quietGoDuringDab && engine.cycleActive && !gaveUpQuieting && macAlertsAudible
        if quiet {
            if s.beep && !quietedByApp {
                wanted.beep = false
                quieting = true
                why.append("GO beeps off during the dab")
            } else if s.beep && quietedByApp {
                quietedByApp = false  // turned back on by hand mid-dab: leave it
            }
        } else if quietedByApp {
            if s.beep { quietedByApp = false } else {
                wanted.beep = true
                restoring = true
                why.append("GO beeps back on")
            }
        }

        if firstThisConnection { syncedThisConnection = true }
        guard wanted != s else { return }
        lastDeviceWrite = Date()
        Log.write(String(format: "GO update: options 0x%02X → 0x%02X, unit/preset 0x%02X → 0x%02X, ap %d dunk %d%@",
                         s.ledSwitch, wanted.ledSwitch, s.tempClass, wanted.tempClass, wanted.ap, wanted.dunk,
                         why.isEmpty ? "" : " (" + why.joined(separator: "; ") + ")"))
        device.write(wanted) { [weak self] ok in
            guard let self else { return }
            let kept = self.device.settings
            if quieting {
                if ok, kept?.beep == false { self.quietedByApp = true } else {
                    self.gaveUpQuieting = true  // don't keep retrying this connection
                    Log.write("GO didn't turn its beeps off; leaving them as they are")
                }
            }
            if restoring, ok, kept?.beep == true { self.quietedByApp = false }
        }
    }

    /// On quit: if the GO's beeps are off because of us, turn them back on first (waits up to ~2 s).
    func restoreGoBeepsBeforeQuit() {
        guard quietedByApp, device.isConnected, var s = device.settings, !s.beep else { return }
        s.beep = true
        var done = false
        device.write(s) { [weak self] ok in
            if ok, self?.device.settings?.beep == true { self?.quietedByApp = false }
            done = true
        }
        let until = Date().addingTimeInterval(2)
        while !done, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        Log.write("quit: GO beeps \(done ? "restored" : "restore timed out")")
    }

    // MARK: Debug command file

    /// Lines written to ~/Library/Application Support/Cooldown/command.txt are run once, then the file is
    /// removed. Results go to the log. GO commands wait (the file stays) until a GO is connected:
    ///   query
    ///   set beep=on preset=ap ap=550 dunk=250 led=0xF7 tc=0x83 lo=500 md=540 hi=580   (any subset)
    /// Window commands run at once: `ui popover`, `ui settings alerts|widget|device|history`, `ui close`.
    static let commandFile = History.folder.deletingLastPathComponent().appendingPathComponent("command.txt")

    private func pollCommands() {
        guard let text = try? String(contentsOf: Self.commandFile, encoding: .utf8) else { return }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        let needsDevice = lines.contains { $0.hasPrefix("query") || $0.hasPrefix("set") }
        if needsDevice, !(device.isConnected && device.settings != nil && !device.busy) { return }
        try? FileManager.default.removeItem(at: Self.commandFile)
        for line in lines {
            let parts = line.split(separator: " ").map(String.init)
            Log.write("command: \(line)")
            switch parts.first {
            case "query":
                device.refreshSettings()
            case "set":
                guard var s = device.settings else { continue }
                for p in parts.dropFirst() {
                    let kv = p.split(separator: "=").map(String.init)
                    guard kv.count == 2 else { continue }
                    switch (kv[0], kv[1].lowercased()) {
                    case ("beep", let v): s.beep = v == "on" || v == "1" || v == "true"
                    case ("preset", let v):
                        if let preset = Preset.allCases.first(where: { "\($0)" == v || $0.label.lowercased() == v }) { s.activePreset = preset }
                    default:
                        let hex = kv[1].lowercased().hasPrefix("0x")
                        guard let v = Int(hex ? String(kv[1].dropFirst(2)) : kv[1], radix: hex ? 16 : 10) else { continue }
                        switch kv[0] {
                        case "tc": s.tempClass = UInt8(v & 0xFF)
                        case "led": s.ledSwitch = UInt8(v & 0xFF)
                        case "lo": s.lo = v
                        case "md": s.md = v
                        case "hi": s.hi = v
                        case "ap": s.ap = v
                        case "dunk": s.dunk = v
                        default: Log.write("  unknown field \(kv[0])")
                        }
                    }
                }
                device.write(s)
            case "ui":
                AppDelegate.shared?.runUICommand(Array(parts.dropFirst()))
            default:
                Log.write("  unknown command")
            }
        }
    }

    // MARK: Display helpers

    enum Zone { case none, tooHot, hot, ready, cooling, dunk }

    func zone(forF t: Double?) -> Zone {
        guard let t else { return .none }
        let dab = Double(prefs.dabTargetF), dunk = Double(prefs.dunkTargetF)
        if t >= dab + 101 { return .tooHot }
        if t > dab + 20 { return .hot }
        if t >= dab - 20 { return .ready }
        if t > dunk { return .cooling }  // no early margin: dunking above the dunk temp is the thing to avoid
        return .dunk
    }

    var statusLine: String {
        switch device.status {
        case .starting: return "Starting…"
        case .bluetoothOff: return "Bluetooth is off"
        case .unauthorized: return "Bluetooth permission needed"
        case .searching: return "Looking for the GO — press its left button 5×"
        case .connecting: return "Connecting…"
        case .connected:
            if engine.tempF == nil { return "Connected — aim at the quartz" }
            return "Connected"
        }
    }
}

extension AppModel.Zone {
    var color: Color {
        switch self {
        case .none: return .secondary
        case .tooHot: return Color(red: 1.0, green: 0.32, blue: 0.28)
        case .hot: return Color(red: 1.0, green: 0.72, blue: 0.2)
        case .ready: return Color(red: 0.3, green: 0.9, blue: 0.45)
        case .cooling: return Color(red: 0.35, green: 0.68, blue: 1.0)
        case .dunk: return Color(red: 0.45, green: 0.85, blue: 1.0)
        }
    }

    /// What the colour means, for a reading on the graph (past or present).
    var name: String {
        switch self {
        case .none: return ""
        case .tooHot: return "Very hot"
        case .hot: return "Hot"
        case .ready: return "Dab temp"
        case .cooling: return "Cooling"
        case .dunk: return "Dunk temp"
        }
    }

    var label: String {
        switch self {
        case .none: return ""
        case .tooHot: return "Very hot"
        case .hot: return "Hot"
        case .ready: return "Dab now"
        case .cooling: return "Cooling"
        case .dunk: return "Dunk now"
        }
    }
}
