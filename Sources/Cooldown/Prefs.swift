import Foundation
import ServiceManagement

/// User preferences, persisted in UserDefaults. All temperatures here are °F.
final class Prefs: ObservableObject {
    static let shared = Prefs()
    /// Demo mode keeps its own settings, so trying it never changes the real ones.
    private let d = DeviceManager.demoRequested ? UserDefaults(suiteName: "io.github.kennethjsmith.cooldown.demo")! : .standard

    @Published var dabTargetF: Int { didSet { d.set(dabTargetF, forKey: "dabTargetF") } }
    @Published var dunkTargetF: Int { didSet { d.set(dunkTargetF, forKey: "dunkTargetF") } }
    /// Second "dunk it" nudge, below the dunk target (the GO reads LOW below ~203 °F).
    @Published var reminderTargetF: Int { didSet { d.set(reminderTargetF, forKey: "reminderTargetF") } }
    @Published var readyAlert: Bool { didSet { d.set(readyAlert, forKey: "readyAlert") } }
    @Published var dunkAlert: Bool { didSet { d.set(dunkAlert, forKey: "dunkAlert") } }
    @Published var reminderAlert: Bool { didSet { d.set(reminderAlert, forKey: "reminderAlert") } }
    @Published var takenOffAlert: Bool { didSet { d.set(takenOffAlert, forKey: "takenOffAlert") } }
    @Published var lowAlert: Bool { didSet { d.set(lowAlert, forKey: "lowAlert") } }
    @Published var movedAwayAlert: Bool { didSet { d.set(movedAwayAlert, forKey: "movedAwayAlert") } }
    @Published var backInViewAlert: Bool { didSet { d.set(backInViewAlert, forKey: "backInViewAlert") } }
    @Published var volume: Double { didSet { d.set(volume, forKey: "volume") } }
    @Published var repeats: Int { didSet { d.set(repeats, forKey: "repeats") } }
    @Published var speak: Bool { didSet { d.set(speak, forKey: "speak") } }
    /// Sound ids from `SoundCatalog`.
    @Published var readySound: String { didSet { d.set(readySound, forKey: "readySound") } }
    @Published var dunkSound: String { didSet { d.set(dunkSound, forKey: "dunkSound") } }
    @Published var reminderSound: String { didSet { d.set(reminderSound, forKey: "reminderSound") } }
    @Published var takenOffSound: String { didSet { d.set(takenOffSound, forKey: "takenOffSound") } }
    @Published var lowSound: String { didSet { d.set(lowSound, forKey: "lowSound") } }
    @Published var movedAwaySound: String { didSet { d.set(movedAwaySound, forKey: "movedAwaySound") } }
    @Published var backInViewSound: String { didSet { d.set(backInViewSound, forKey: "backInViewSound") } }
    /// Where alerts play: `AudioOutputs.system` (the Mac's current output) and/or device UIDs.
    @Published var alertOutputs: [String] { didSet { d.set(alertOutputs, forKey: "alertOutputs") } }
    @Published var widgetVisible: Bool { didSet { d.set(widgetVisible, forKey: "widgetVisible") } }
    @Published var widgetFloats: Bool { didSet { d.set(widgetFloats, forKey: "widgetFloats") } }
    @Published var widgetLarge: Bool { didSet { d.set(widgetLarge, forKey: "widgetLarge") } }
    @Published var widgetLocked: Bool { didSet { d.set(widgetLocked, forKey: "widgetLocked") } }
    @Published var showCelsius: Bool { didSet { d.set(showCelsius, forKey: "showCelsius") } }
    @Published var syncTargetsToDevice: Bool { didSet { d.set(syncTargetsToDevice, forKey: "syncTargetsToDevice") } }
    /// Turn the GO's own Sound Alerts off while Cooldown is announcing a dab, and back on after.
    @Published var quietGoDuringDab: Bool { didSet { d.set(quietGoDuringDab, forKey: "quietGoDuringDab") } }

    private init() {
        d.register(defaults: [
            "dabTargetF": 550, "dunkTargetF": 250, "reminderTargetF": 230, "readyAlert": true, "dunkAlert": true,
            "reminderAlert": true, "takenOffAlert": true, "lowAlert": true,
            "reminderSound": SoundCatalog.defaultReminder, "takenOffSound": SoundCatalog.defaultTakenOff,
            "lowSound": SoundCatalog.defaultLow, "movedAwayAlert": true, "movedAwaySound": SoundCatalog.defaultMovedAway,
            "backInViewAlert": true, "backInViewSound": SoundCatalog.defaultBackInView,
            "volume": 0.8, "repeats": 2, "speak": false,
            "readySound": SoundCatalog.defaultReady, "dunkSound": SoundCatalog.defaultDunk,
            "alertOutputs": [AudioOutputs.system],
            "widgetVisible": true, "widgetFloats": true, "widgetLarge": false, "widgetLocked": false, "showCelsius": false,
            "syncTargetsToDevice": true, "quietGoDuringDab": true,
        ])
        dabTargetF = d.integer(forKey: "dabTargetF")
        dunkTargetF = d.integer(forKey: "dunkTargetF")
        reminderTargetF = d.integer(forKey: "reminderTargetF")
        readyAlert = d.bool(forKey: "readyAlert")
        dunkAlert = d.bool(forKey: "dunkAlert")
        reminderAlert = d.bool(forKey: "reminderAlert")
        takenOffAlert = d.bool(forKey: "takenOffAlert")
        lowAlert = d.bool(forKey: "lowAlert")
        movedAwayAlert = d.bool(forKey: "movedAwayAlert")
        backInViewAlert = d.bool(forKey: "backInViewAlert")
        volume = d.double(forKey: "volume")
        repeats = d.integer(forKey: "repeats")
        speak = d.bool(forKey: "speak")
        readySound = d.string(forKey: "readySound") ?? SoundCatalog.defaultReady
        dunkSound = d.string(forKey: "dunkSound") ?? SoundCatalog.defaultDunk
        reminderSound = d.string(forKey: "reminderSound") ?? SoundCatalog.defaultReminder
        takenOffSound = d.string(forKey: "takenOffSound") ?? SoundCatalog.defaultTakenOff
        lowSound = d.string(forKey: "lowSound") ?? SoundCatalog.defaultLow
        movedAwaySound = d.string(forKey: "movedAwaySound") ?? SoundCatalog.defaultMovedAway
        backInViewSound = d.string(forKey: "backInViewSound") ?? SoundCatalog.defaultBackInView
        alertOutputs = d.stringArray(forKey: "alertOutputs") ?? [AudioOutputs.system]
        widgetVisible = d.bool(forKey: "widgetVisible")
        widgetFloats = d.bool(forKey: "widgetFloats")
        widgetLarge = d.bool(forKey: "widgetLarge")
        widgetLocked = d.bool(forKey: "widgetLocked")
        showCelsius = d.bool(forKey: "showCelsius")
        syncTargetsToDevice = d.bool(forKey: "syncTargetsToDevice")
        quietGoDuringDab = d.bool(forKey: "quietGoDuringDab")
    }

    func isEnabled(_ a: AlertEngine.Alert) -> Bool {
        switch a {
        case .ready: return readyAlert
        case .dunk: return dunkAlert
        case .reminder: return reminderAlert
        case .takenOff: return takenOffAlert
        case .cooledToLow: return lowAlert
        case .movedAway: return movedAwayAlert
        case .backInView: return backInViewAlert
        }
    }

    func sound(for a: AlertEngine.Alert) -> String {
        switch a {
        case .ready: return readySound
        case .dunk: return dunkSound
        case .reminder: return reminderSound
        case .takenOff: return takenOffSound
        case .cooledToLow: return lowSound
        case .movedAway: return movedAwaySound
        case .backInView: return backInViewSound
        }
    }

    /// Formats a °F value in the user's display unit, e.g. "550°".
    func format(f: Double, unit: Bool = false) -> String {
        let v = showCelsius ? Temp.c(fromF: f) : f
        return "\(Int(v.rounded()))°" + (unit ? (showCelsius ? "C" : "F") : "")
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Launch at login change failed: \(error)")
            }
        }
    }
}
