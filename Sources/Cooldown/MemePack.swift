import AVFoundation
import Foundation

/// An optional set of meme sound effects, downloaded from myinstants.com onto this Mac when asked.
/// They belong to their creators, so the repository only holds these links, never the audio.
enum MemePack {
    struct Clip {
        let name: String
        let url: String
        /// Alert this clip becomes the sound for when the pack is applied.
        var alert: AlertEngine.Alert? = nil
        /// Keep only the first this-many seconds (with a short fade-out).
        var trim: TimeInterval? = nil
    }

    static let clips: [Clip] = [
        Clip(name: "Vine boom", url: "https://www.myinstants.com/media/sounds/vine-boom.mp3", alert: .ready),
        Clip(name: "Eeeeee", url: "https://www.myinstants.com/media/sounds/eeeeee_1.mp3", alert: .dunk),
        Clip(name: "He's sitting there", url: "https://www.myinstants.com/media/sounds/hes-sitting-there.mp3", alert: .reminder),
        Clip(name: "Great job", url: "https://www.myinstants.com/media/sounds/great-job.mp3", alert: .takenOff),
        Clip(name: "Bruh", url: "https://www.myinstants.com/media/sounds/movie_1.mp3", alert: .cooledToLow),
        Clip(name: "Faaah", url: "https://www.myinstants.com/media/sounds/faaah.mp3", trim: 1.63),
        Clip(name: "Genius", url: "https://www.myinstants.com/media/sounds/genius.mp3"),
        Clip(name: "It's a mess", url: "https://www.myinstants.com/media/sounds/its-a-mess.mp3"),
        Clip(name: "It's one of those", url: "https://www.myinstants.com/media/sounds/its-one-of-those.mp3"),
    ]

    static var folder: URL { SoundCatalog.customDir.appendingPathComponent("Meme Pack", isDirectory: true) }

    static func file(for clip: Clip) -> URL {
        folder.appendingPathComponent(clip.name + (clip.trim == nil ? ".mp3" : ".caf"))
    }

    static var isInstalled: Bool {
        clips.allSatisfy { FileManager.default.fileExists(atPath: file(for: $0).path) }
    }

    /// Downloads every clip (skipping ones already there), then calls back on the main thread with
    /// the names that failed (empty = all good).
    static func download(completion: @escaping ([String]) -> Void) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let group = DispatchGroup()
        var failed: [String] = []
        let lock = NSLock()
        var request = URLRequest(url: URL(string: "https://www.myinstants.com")!)
        request.setValue("Mozilla/5.0 (Macintosh) Cooldown", forHTTPHeaderField: "User-Agent")
        for clip in clips where !FileManager.default.fileExists(atPath: file(for: clip).path) {
            guard let url = URL(string: clip.url) else { continue }
            group.enter()
            request.url = url
            URLSession.shared.downloadTask(with: request) { tmp, response, error in
                defer { group.leave() }
                let ok = (response as? HTTPURLResponse)?.statusCode == 200
                guard ok, let tmp, error == nil, save(tmp, as: clip) else {
                    lock.lock(); failed.append(clip.name); lock.unlock()
                    Log.write("meme pack: \(clip.name) failed (\(error?.localizedDescription ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"))")
                    return
                }
            }.resume()
        }
        group.notify(queue: .main) { completion(failed) }
    }

    /// Makes the pack's clips the alert sounds.
    static func apply(to prefs: Prefs) {
        for clip in clips {
            guard let alert = clip.alert else { continue }
            let id = "file:" + file(for: clip).path
            switch alert {
            case .ready: prefs.readySound = id
            case .dunk: prefs.dunkSound = id
            case .reminder: prefs.reminderSound = id
            case .takenOff: prefs.takenOffSound = id
            case .cooledToLow: prefs.lowSound = id
            case .movedAway: prefs.movedAwaySound = id
            case .backInView: prefs.backInViewSound = id
            }
        }
    }

    private static func save(_ tmp: URL, as clip: Clip) -> Bool {
        let dest = file(for: clip)
        guard let seconds = clip.trim else {
            try? FileManager.default.removeItem(at: dest)
            return (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil
        }
        return trim(tmp, to: dest, seconds: seconds)
    }

    /// Writes the first `seconds` of a clip, fading out over the last 0.18 s.
    private static func trim(_ src: URL, to dest: URL, seconds: TimeInterval) -> Bool {
        guard let file = try? AVAudioFile(forReading: src) else { return false }
        let format = file.processingFormat
        let frames = AVAudioFrameCount(min(Double(file.length), seconds * format.sampleRate))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              (try? file.read(into: buffer, frameCount: frames)) != nil,
              let channels = buffer.floatChannelData else { return false }
        let n = Int(buffer.frameLength)
        let fade = min(n, Int(0.18 * format.sampleRate))
        for c in 0..<Int(format.channelCount) {
            for i in 0..<fade { channels[c][n - fade + i] *= Float(fade - i) / Float(fade) }
        }
        try? FileManager.default.removeItem(at: dest)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                                       AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        guard let out = try? AVAudioFile(forWriting: dest, settings: settings, commonFormat: format.commonFormat,
                                         interleaved: format.isInterleaved) else { return false }
        return (try? out.write(from: buffer)) != nil
    }
}
