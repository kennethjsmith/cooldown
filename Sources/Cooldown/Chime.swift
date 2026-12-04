import AppKit
import AVFoundation
import CoreAudio

// MARK: Sound catalog

struct SoundOption: Identifiable, Hashable {
    let id: String     // "synth:<name>" or "file:<path>"
    let name: String
}

struct SoundGroup: Identifiable {
    let id: String
    let title: String
    let options: [SoundOption]
}

/// Every sound the alerts can use: the voice lines and effects bundled with the app (Kenney, CC0),
/// tones synthesized in code, the optional meme pack, files the user added, ~/Library/Sounds, and the
/// Mac's own alert sounds and tones (played from the Mac, never redistributed).
///
/// Ids: "bundle:<file>" (inside the app), "synth:<name>", "file:<absolute path>".
enum SoundCatalog {
    static let defaultReady = "bundle:Ready.m4a"
    static let defaultDunk = "bundle:Go.m4a"
    static let defaultReminder = "bundle:Hurry up.m4a"
    static let defaultTakenOff = "bundle:Congratulations.m4a"
    static let defaultLow = "bundle:Time over.m4a"
    static let defaultMovedAway = "bundle:Buzz.m4a"
    static let defaultBackInView = "bundle:Confirm.m4a"

    static func defaultSound(for a: AlertEngine.Alert) -> String {
        switch a {
        case .ready: return defaultReady
        case .dunk: return defaultDunk
        case .reminder: return defaultReminder
        case .takenOff: return defaultTakenOff
        case .cooledToLow: return defaultLow
        case .movedAway: return defaultMovedAway
        case .backInView: return defaultBackInView
        }
    }

    static let synth: [SoundOption] = [
        SoundOption(id: "synth:rising", name: "Rising chime"),
        SoundOption(id: "synth:beeps", name: "Three beeps"),
        SoundOption(id: "synth:bell", name: "Bell"),
        SoundOption(id: "synth:alarm", name: "Alarm"),
        SoundOption(id: "synth:yay", name: "Well done"),
        SoundOption(id: "synth:sad", name: "Too late"),
    ]

    /// User-added sounds are copied here so they keep working if the original file moves.
    static var customDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cooldown/Sounds", isDirectory: true)
    }

    static var bundledDir: URL? { Bundle.main.resourceURL?.appendingPathComponent("Sounds", isDirectory: true) }

    private static let tones = "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/AlertTones"
    private static let systemGroups: [SoundGroup] = [
        folder("mac", "Mac alert sounds", "/System/Library/Sounds"),
        folder("modern", "Modern tones", tones + "/Modern"),
        folder("classic", "Classic tones", tones + "/Classic"),
        folder("encore", "More tones", tones + "/EncoreInfinitum"),
    ]

    static func groups() -> [SoundGroup] {
        let custom = folder("custom", "Your sounds", customDir.path)
        let memes = folder("memes", "Meme pack", MemePack.folder.path)
        let bundled = bundledDir.map { folder("bundled", "Cooldown", $0.path, idPrefix: "bundle:") }
            ?? SoundGroup(id: "bundled", title: "Cooldown", options: [])
        // ~/Library/Sounds is a shared folder that other apps use for custom sounds too.
        let library = folder("library", "Sounds folder (~/Library/Sounds)",
                             FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds").path)
        let names = Set(custom.options.map { $0.name.lowercased() })
        let shared = SoundGroup(id: library.id, title: library.title,
                                options: library.options.filter { !names.contains($0.name.lowercased()) })
        return ([custom, memes, bundled, SoundGroup(id: "synth", title: "Tones", options: synth), shared] + systemGroups)
            .filter { !$0.options.isEmpty }
    }

    static func name(of id: String) -> String {
        if let s = synth.first(where: { $0.id == id }) { return s.name }
        if id.hasPrefix("bundle:") { return displayName(String(id.dropFirst(7))) }
        return id.hasPrefix("file:") ? displayName(String(id.dropFirst(5))) : id
    }

    /// The file behind a sound id (nil for synthesized ones).
    static func url(of id: String) -> URL? {
        if id.hasPrefix("bundle:") { return bundledDir?.appendingPathComponent(String(id.dropFirst(7))) }
        if id.hasPrefix("file:") { return URL(fileURLWithPath: String(id.dropFirst(5))) }
        return nil
    }

    private static func folder(_ id: String, _ title: String, _ path: String, idPrefix: String = "file:") -> SoundGroup {
        let audio: Set<String> = ["aiff", "aif", "caf", "m4r", "m4a", "mp3", "wav"]
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
            .filter { audio.contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return SoundGroup(id: id, title: title, options: files.map {
            let full = (path as NSString).appendingPathComponent($0)
            return SoundOption(id: idPrefix == "file:" ? "file:" + full : idPrefix + $0, name: displayName(full))
        })
    }

    private static func displayName(_ path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            .replacingOccurrences(of: "-EncoreInfinitum", with: "")
    }

    /// Copies an audio file into the custom folder and returns its sound id.
    static func add(_ url: URL) throws -> String {
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        var dest = customDir.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            dest = customDir.appendingPathComponent(url.deletingPathExtension().lastPathComponent + " " +
                                                    String(UUID().uuidString.prefix(4)) + "." + url.pathExtension)
        }
        try FileManager.default.copyItem(at: url, to: dest)
        return "file:" + dest.path
    }
}

// MARK: Audio outputs

struct AudioOutput: Identifiable, Hashable {
    let id: String     // CoreAudio device UID
    let name: String
}

/// The Mac's sound outputs, kept current as devices come and go or the default output changes.
final class AudioOutputs: ObservableObject {
    static let shared = AudioOutputs()
    /// Pseudo-UID meaning "whatever the Mac's sound output is set to right now".
    static let system = "system"

    @Published private(set) var all: [AudioOutput] = []
    @Published private(set) var defaultUID: String?

    private init() {
        refresh()
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var addr = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
                self?.refresh()
            }
        }
    }

    func refresh() {
        all = Self.deviceIDs().compactMap { id in
            guard Self.hasOutput(id), !Self.isHidden(id),
                  let uid = Self.string(id, kAudioDevicePropertyDeviceUID),
                  let name = Self.string(id, kAudioObjectPropertyName) else { return nil }
            return AudioOutput(id: uid, name: name)
        }
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        defaultUID = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr
            ? Self.string(dev, kAudioDevicePropertyDeviceUID) : nil
    }

    func name(of uid: String?) -> String {
        guard let uid else { return "default output" }
        return all.first { $0.id == uid }?.name ?? "unplugged device"
    }

    /// Turns the saved selection into concrete device UIDs (deduplicated, unplugged ones dropped).
    /// Never empty: falls back to the Mac's current output (nil = let the system choose).
    func resolve(_ selection: [String]) -> [String?] {
        var out: [String] = []
        for s in selection {
            let uid = s == Self.system ? defaultUID : s
            if let uid, all.contains(where: { $0.id == uid }), !out.contains(uid) { out.append(uid) }
        }
        return out.isEmpty ? [defaultUID] : out
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        deviceIDs().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    static func defaultDeviceID() -> AudioDeviceID? {
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr,
              dev != kAudioObjectUnknown else { return nil }
        return dev
    }

    /// The output is muted or at zero volume (where the device reports either; HDMI to a TV usually doesn't),
    /// or it is a wireless headset that is switched off.
    static func isSilent(_ uid: String?) -> Bool {
        if HeadsetLink.shared.isOff(outputNamed: shared.name(of: uid ?? shared.defaultUID)) { return true }
        guard let dev = uid.flatMap(deviceID(forUID:)) ?? defaultDeviceID() else { return false }
        var mute = address(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput)
        var m: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(dev, &mute), AudioObjectGetPropertyData(dev, &mute, 0, nil, &size, &m) == noErr, m != 0 { return true }
        for element in [kAudioObjectPropertyElementMain, 1] {
            var vol = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: element)
            var v: Float32 = 1
            var vsize = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectHasProperty(dev, &vol), AudioObjectGetPropertyData(dev, &vol, 0, nil, &vsize, &v) == noErr { return v < 0.01 }
        }
        return false
    }

    /// Something (any app) is playing through this output right now, so it's awake.
    static func isRunning(_ device: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &running) == noErr && running != 0
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func hasOutput(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func isHidden(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyIsHidden)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr && v != 0
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

// MARK: Playback

/// Plays alert sounds on one or more outputs at once (e.g. the headset and the speakers).
final class Chime {
    static let shared = Chime()
    private var playing: [AVAudioPlayer] = []
    private var current = UUID()

    /// `--mute`: no sound at all (for unattended demo runs).
    private let muted = CommandLine.arguments.contains("--mute")

    /// Plays an alert per the user's settings and returns a one-line description for the log.
    @discardableResult
    func play(_ alert: AlertEngine.Alert, prefs: Prefs) -> String {
        guard !muted else { return "muted" }
        let id = prefs.sound(for: alert)
        let outputs = AudioOutputs.shared.resolve(prefs.alertOutputs)
        // The "you need to act" alerts repeat per the setting; the reactions play once.
        let repeats = [.ready, .dunk, .reminder].contains(alert) ? max(1, prefs.repeats) : 1
        stop()
        var lines: [String] = []
        var longest: TimeInterval = 0
        for uid in outputs {
            let (ok, seconds) = start(id, fallback: SoundCatalog.defaultSound(for: alert),
                                      on: uid, volume: prefs.volume, repeats: repeats)
            longest = max(longest, seconds)
            let name = AudioOutputs.shared.name(of: uid)
            lines.append("\(name) \(ok ? "ok" : "FAILED")" + (AudioOutputs.isSilent(uid) ? " (muted or headset off)" : ""))
        }
        if prefs.speak, alert == .ready || alert == .dunk || alert == .reminder {
            let phrase = alert == .ready ? "Ready to dab" : "Dunk it"
            let token = current
            Voice.file(for: phrase) { [weak self] url in
                guard let self, let url, token == self.current else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + longest + 0.15) {
                    guard token == self.current else { return }
                    for uid in outputs { _ = self.start("file:" + url.path, fallback: nil, on: uid, volume: prefs.volume, repeats: 1) }
                }
            }
        }
        return "\(SoundCatalog.name(of: id)) ×\(repeats) on " + lines.joined(separator: ", ")
    }

    /// Plays one sound once, for auditioning in Settings.
    func preview(_ id: String, prefs: Prefs) {
        guard !muted else { return }
        stop()
        for uid in AudioOutputs.shared.resolve(prefs.alertOutputs) {
            _ = start(id, fallback: nil, on: uid, volume: prefs.volume, repeats: 1)
        }
    }

    /// Plays the ready sound on a single output, to check it's the one you can hear.
    func preview(output uid: String?, prefs: Prefs) {
        guard !muted else { return }
        stop()
        _ = start(prefs.readySound, fallback: SoundCatalog.defaultReady, on: uid, volume: prefs.volume, repeats: 1)
    }

    func stop() {
        current = UUID()
        playing.forEach { $0.stop() }
        playing.removeAll()
    }

    /// Returns whether playback started and how long it will run (all repeats).
    private func start(_ id: String, fallback: String?, on uid: String?, volume: Double, repeats: Int) -> (Bool, TimeInterval) {
        guard let player = makePlayer(id) ?? fallback.flatMap(makePlayer) ?? (fallback != nil ? makePlayer("synth:rising") : nil) else {
            Log.write("sound \(id) could not be loaded")
            return (false, 0)
        }
        if let uid { player.currentDevice = uid }
        player.volume = Float(max(0, min(1, volume)))
        player.prepareToPlay()
        let gap = 0.35
        let count = max(1, repeats)
        let token = current
        let length = Double(count) * player.duration + Double(count - 1) * gap
        // An idle output (the USB speakers) needs a moment to wake before the sound starts.
        let delay = OutputWaker.shared.prepare(uid, playing: length)
        playing.append(player)
        let ok = delay > 0 ? player.play(atTime: player.deviceCurrentTime + delay) : player.play()
        for i in 1..<count {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + Double(i) * (player.duration + gap)) { [weak self] in
                guard let self, token == self.current else { return }
                player.currentTime = 0
                player.play()
            }
        }
        let total = delay + length
        DispatchQueue.main.asyncAfter(deadline: .now() + total + 1) { [weak self] in
            self?.playing.removeAll { $0 === player }
        }
        return (ok, total)
    }

    private func makePlayer(_ id: String) -> AVAudioPlayer? {
        if id.hasPrefix("synth:") {
            guard let notes = Synth.sounds[String(id.dropFirst(6))] else { return nil }
            return try? AVAudioPlayer(data: Synth.wav(Synth.render(notes)), fileTypeHint: AVFileType.wav.rawValue)
        }
        guard let url = SoundCatalog.url(of: id) else { return nil }
        // .m4r ringtones are plain AAC in an MPEG-4 container; the extension alone confuses the decoder.
        let hint = url.pathExtension.lowercased() == "m4r" ? AVFileType.m4a.rawValue : nil
        return try? AVAudioPlayer(contentsOf: url, fileTypeHint: hint)
    }
}

// MARK: Waking idle outputs

/// Some speakers (USB ones especially) stay muted for about half a second after
/// audio starts, which can swallow a short clip entirely. So before playing on an output that's
/// idle, it is opened with a silent AVAudioEngine and given a second to wake; it then stays open for a
/// while after, so back-to-back sounds (trying a few in Settings, dunk then reminder) start at once.
final class OutputWaker {
    static let shared = OutputWaker()
    static let wake: TimeInterval = 1.0
    static let linger: TimeInterval = 10

    private struct Open { let engine: AVAudioEngine; var timer: Timer?; var observer: NSObjectProtocol? }
    private var open: [String: Open] = [:]

    /// Makes sure `uid` (nil = the Mac's current output) is awake and stays so for `seconds` plus the
    /// linger. Returns how long to wait before starting the sound: 0 if it was already awake.
    func prepare(_ uid: String?, playing seconds: TimeInterval) -> TimeInterval {
        let key = uid ?? AudioOutputs.system
        guard let device = uid.flatMap(AudioOutputs.deviceID(forUID:)) ?? AudioOutputs.defaultDeviceID() else { return 0 }
        let ours = open[key]?.engine.isRunning == true
        // Awake already: ours is holding it open, or another app is playing through it.
        let awake = ours || AudioOutputs.isRunning(device)
        if !ours {
            close(key)
            let e = AVAudioEngine()
            try? e.outputNode.auAudioUnit.setDeviceID(device)
            _ = e.mainMixerNode  // connects the mixer to the output; there's nothing to run without it
            guard (try? e.start()) != nil else { return awake ? 0 : Self.wake }
            let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e,
                                                                  queue: .main) { [weak self] _ in self?.close(key) }
            open[key] = Open(engine: e, timer: nil, observer: observer)
        }
        let delay = awake ? 0 : Self.wake
        open[key]?.timer?.invalidate()
        open[key]?.timer = Timer.scheduledTimer(withTimeInterval: delay + seconds + Self.linger, repeats: false) { [weak self] _ in
            self?.close(key)
        }
        return delay
    }

    private func close(_ key: String) {
        guard let o = open.removeValue(forKey: key) else { return }
        o.timer?.invalidate()
        if let observer = o.observer { NotificationCenter.default.removeObserver(observer) }
        o.engine.stop()
    }
}

// MARK: Spoken alerts

/// Renders phrases to audio files once (with the system voice) so they can be played on any output.
enum Voice {
    private static let queue = DispatchQueue(label: "voice")
    private static var dir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("io.github.kennethjsmith.cooldown/voice")
    }

    static func file(for phrase: String, completion: @escaping (URL?) -> Void) {
        queue.async {
            let url = dir.appendingPathComponent(phrase.replacingOccurrences(of: " ", with: "-") + ".aiff")
            if !FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                p.arguments = ["-o", url.path, phrase]
                try? p.run()
                p.waitUntilExit()
            }
            let ok = FileManager.default.fileExists(atPath: url.path)
            DispatchQueue.main.async { completion(ok ? url : nil) }
        }
    }

    /// Renders the alert phrases ahead of time so the first spoken alert isn't delayed.
    static func warmUp() {
        for phrase in ["Ready to dab", "Dunk it"] { file(for: phrase) { _ in } }
    }
}

// MARK: Synthesized sounds

enum Synth {
    enum Timbre { case soft, bell, beep }
    struct Note { let hz: Double; let seconds: Double; let gap: Double; var timbre: Timbre = .soft }

    static let sounds: [String: [Note]] = [
        // Rising three-note chime: "ready to dab".
        "rising": [Note(hz: 880, seconds: 0.16, gap: 0.03), Note(hz: 1174.66, seconds: 0.16, gap: 0.03),
                   Note(hz: 1567.98, seconds: 0.42, gap: 0)],
        // Three quick lower beeps: "dunk now".
        "beeps": [Note(hz: 659.25, seconds: 0.13, gap: 0.09), Note(hz: 659.25, seconds: 0.13, gap: 0.09),
                  Note(hz: 523.25, seconds: 0.32, gap: 0)],
        // Two struck bells, a fifth apart.
        "bell": [Note(hz: 783.99, seconds: 0.9, gap: 0, timbre: .bell), Note(hz: 1046.5, seconds: 1.4, gap: 0, timbre: .bell)],
        // Quick rising arpeggio: "nice, you took it off in time".
        "yay": [Note(hz: 523.25, seconds: 0.09, gap: 0.01), Note(hz: 659.25, seconds: 0.09, gap: 0.01),
                Note(hz: 783.99, seconds: 0.09, gap: 0.01), Note(hz: 1046.5, seconds: 0.5, gap: 0)],
        // Slow falling "wah wah": "left it too long".
        "sad": [Note(hz: 392, seconds: 0.35, gap: 0.05), Note(hz: 369.99, seconds: 0.35, gap: 0.05),
                Note(hz: 349.23, seconds: 0.35, gap: 0.05), Note(hz: 329.63, seconds: 0.9, gap: 0)],
        // Insistent alarm-clock beeping: hard to miss.
        "alarm": (0..<2).flatMap { _ in
            [Note(hz: 1760, seconds: 0.08, gap: 0.06, timbre: .beep), Note(hz: 1760, seconds: 0.08, gap: 0.06, timbre: .beep),
             Note(hz: 1760, seconds: 0.08, gap: 0.06, timbre: .beep), Note(hz: 1760, seconds: 0.08, gap: 0.3, timbre: .beep)]
        },
    ]

    static let sampleRate = 44_100.0

    static func render(_ notes: [Note]) -> [Float] {
        var out: [Float] = []
        for n in notes {
            let count = Int(sampleRate * n.seconds)
            var tone = [Float](repeating: 0, count: count)
            for i in 0..<count {
                let t = Double(i) / sampleRate
                let w = 2 * Double.pi * n.hz * t
                let s: Double
                switch n.timbre {
                case .soft:
                    // Soft attack, exponential decay; a little second harmonic for a bell-like tone.
                    s = (sin(w) + 0.25 * sin(2 * w)) * min(1, t / 0.008) * exp(-t * 5.5 / n.seconds) * 0.55
                case .bell:
                    // Inharmonic partials that die away faster than the fundamental.
                    s = (sin(w) + 0.5 * sin(2.76 * w) * exp(-t * 4) + 0.25 * sin(5.4 * w) * exp(-t * 8))
                        * min(1, t / 0.003) * exp(-t * 3.2 / n.seconds) * 0.45
                case .beep:
                    // Rounded square wave with 5 ms edges.
                    let edge = min(1, t / 0.005, (n.seconds - t) / 0.005)
                    s = (sin(w) + sin(3 * w) / 3 + sin(5 * w) / 5) * edge * 0.4
                }
                tone[i] = Float(s)
            }
            out += tone
            out += [Float](repeating: 0, count: Int(sampleRate * n.gap))
        }
        return out
    }

    /// 16-bit mono PCM WAV.
    static func wav(_ samples: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let rate = UInt32(sampleRate)
        let bytes = UInt32(samples.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + bytes)
        d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(bytes)
        for s in samples {
            u16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * Float(Int16.max))))
        }
        return d
    }
}

// MARK: Self-test

enum SoundCheck {
    /// `Cooldown --sound-check`: lists outputs and confirms every catalog sound loads.
    static func run() -> Int32 {
        let outputs = AudioOutputs.shared
        print("Outputs:")
        for o in outputs.all { print("  \(o.id == outputs.defaultUID ? "*" : " ") \(o.name)  [\(o.id)]") }
        var failed = 0, total = 0
        for g in SoundCatalog.groups() {
            for o in g.options {
                total += 1
                let player: AVAudioPlayer?
                if o.id.hasPrefix("synth:") {
                    player = try? AVAudioPlayer(data: Synth.wav(Synth.render(Synth.sounds[String(o.id.dropFirst(6))] ?? [])),
                                                fileTypeHint: AVFileType.wav.rawValue)
                } else if let url = SoundCatalog.url(of: o.id) {
                    player = try? AVAudioPlayer(contentsOf: url, fileTypeHint: url.pathExtension.lowercased() == "m4r" ? AVFileType.m4a.rawValue : nil)
                } else {
                    player = nil
                }
                if let player, player.duration > 0 {
                    if g.id == "synth" || g.id == "bundled" || g.id == "memes" { print(String(format: "  ok  %-28@ %.2fs", "\(g.title): \(o.name)" as NSString, player.duration)) }
                } else {
                    failed += 1
                    print("  FAILED \(g.title): \(o.name)")
                }
            }
        }
        print("\(total - failed)/\(total) sounds load")
        if let dev = AudioOutputs.defaultDeviceID() {
            let before = AudioOutputs.isRunning(dev)
            let delay = OutputWaker.shared.prepare(nil, playing: 0)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            print("wake \(outputs.name(of: outputs.defaultUID)): running before \(before), wait \(delay)s, running after \(AudioOutputs.isRunning(dev))")
        }
        return failed == 0 ? 0 : 1
    }
}
