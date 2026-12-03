import Foundation

/// One heat-and-cool cycle, saved as JSON in ~/Library/Application Support/Cooldown/Sessions.
struct DabSession: Codable, Identifiable, Hashable {
    var id: String { start.ISO8601Format() }
    var start: Date
    var end: Date
    var peakF: Double
    var dabTargetF: Int
    var dunkTargetF: Int
    var readyAt: Date?
    var dunkAt: Date?
    /// Seconds after `start`, °F.
    var samples: [Sample]
    /// Every cue the engine reached, played or not (sessions saved before this was added have none).
    var cues: [Cue]?

    struct Sample: Codable, Hashable {
        var t: Double
        var f: Double
    }

    struct Cue: Codable, Hashable {
        /// `AlertEngine.Alert` raw value.
        var alert: String
        /// Seconds after `start`, and the reading then (°F; the last reading for taken-off / LOW).
        var t: Double
        var f: Double
    }

    /// The cues, falling back to the ready/dunk times older sessions recorded.
    var allCues: [Cue] {
        if let cues, !cues.isEmpty { return cues }
        func cue(_ a: AlertEngine.Alert, _ d: Date?) -> Cue? {
            guard let d else { return nil }
            let t = d.timeIntervalSince(start)
            let f = samples.min { abs($0.t - t) < abs($1.t - t) }?.f ?? 0
            return Cue(alert: a.rawValue, t: t, f: f)
        }
        return [cue(.ready, readyAt), cue(.dunk, dunkAt)].compactMap { $0 }
    }

    /// Readings further apart than this mean the GO wasn't seeing the quartz in between.
    static let gapSeconds = 2.5

    /// The hottest reading and when it was (seconds after `start`).
    var peak: Sample? { samples.max { $0.f < $1.f } }

    /// Seconds from the peak down to `f`, if the session cooled that far.
    func secondsFromPeak(to f: Double) -> Double? {
        guard let i = samples.indices.max(by: { samples[$0].f < samples[$1].f }),
              let hit = samples[i...].first(where: { $0.f <= f }) else { return nil }
        return hit.t - samples[i].t
    }

    var readyToDunk: TimeInterval? {
        guard let r = readyAt, let d = dunkAt, d > r else { return nil }
        return d.timeIntervalSince(r)
    }
}

/// Records sessions from the smoothed stream: starts when the quartz is read hot, ends after 90 s
/// without readings (the GO stops sending numbers once it's pointed away or below range).
final class History: ObservableObject {
    @Published private(set) var sessions: [DabSession] = []
    @Published private(set) var current: DabSession?
    /// False in demo mode: sessions are kept in memory only.
    let persist: Bool

    private let startThresholdF = 350.0
    private var lastReadingAt: Date?

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Cooldown/Sessions", isDirectory: true)
    }

    /// `loadFromDisk: false` (demo mode) starts empty and keeps everything in memory.
    init(loadFromDisk: Bool = true) {
        persist = loadFromDisk
        if loadFromDisk { load() }
    }

    /// Adds a finished session without saving it (the demo's stand-in for a previous dab).
    func seed(_ s: DabSession) {
        sessions.append(s)
        sessions.sort { $0.start > $1.start }
    }

    /// The demo's "previous dab": the bundled recording run through the engine a little cooler and a little
    /// slower, dated yesterday, so the comparison line and averages have something to show without touching
    /// anyone's real history.
    static func demoPrevious(csv: URL, prefs: Prefs) -> DabSession? {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        guard let text = try? String(contentsOf: csv, encoding: .utf8) else { return nil }
        let engine = AlertEngine(prefs: prefs)
        let history = History(loadFromDisk: false)
        engine.onCue = { a, date in history.mark(a, at: date, f: engine.tempF) }
        let base = Calendar.current.date(byAdding: .day, value: -1, to: Date())!.addingTimeInterval(-3 * 3600)
        var t0: Date?
        for line in text.split(whereSeparator: \.isNewline).dropFirst() {
            let cols = line.split(separator: ",")
            guard cols.count >= 2, let d = fmt.date(from: String(cols[0])), let c = Int(cols[1]) else { continue }
            t0 = t0 ?? d
            let date = base.addingTimeInterval(d.timeIntervalSince(t0!) * 1.06)
            engine.ingest(date, celsius: c == 0 ? nil : Int((Double(c) * 0.975).rounded()))
            history.ingest(date, f: engine.tempF, prefs: prefs)
        }
        history.finish()
        return history.sessions.first
    }

    func ingest(_ date: Date, f: Double?, prefs: Prefs) {
        if let f {
            lastReadingAt = date
            if current == nil, f >= startThresholdF {
                current = DabSession(start: date, end: date, peakF: f, dabTargetF: prefs.dabTargetF,
                                     dunkTargetF: prefs.dunkTargetF, samples: [])
            }
            guard var s = current else { return }
            s.samples.append(.init(t: date.timeIntervalSince(s.start), f: (f * 10).rounded() / 10))
            s.end = date
            s.peakF = max(s.peakF, f)
            current = s
        } else if let last = lastReadingAt, date.timeIntervalSince(last) > 90 {
            finish()
        }
    }

    /// Called periodically so a session closes even when no frames arrive at all (GO switched off).
    func tick(_ now: Date) {
        if current != nil, let last = lastReadingAt, now.timeIntervalSince(last) > 90 { finish() }
    }

    func mark(_ alert: AlertEngine.Alert, at date: Date, f: Double?) {
        guard alert != .backInView else { return }  // a sound only; the graph already shows the reading resume
        guard let s = current else { return }
        switch alert {
        case .ready: current?.readyAt = date
        case .dunk: current?.dunkAt = date
        default: break
        }
        let reading = f ?? s.samples.last?.f ?? 0
        current?.cues = (s.cues ?? []) + [.init(alert: alert.rawValue, t: date.timeIntervalSince(s.start), f: (reading * 10).rounded() / 10)]
    }

    func finish() {
        guard let s = current else { return }
        current = nil
        guard s.end.timeIntervalSince(s.start) >= 20, s.samples.count >= 10 else { return }
        if persist { save(s) }
        sessions.insert(s, at: 0)
    }

    func delete(_ s: DabSession) {
        try? FileManager.default.removeItem(at: url(for: s))
        sessions.removeAll { $0 == s }
    }

    private func url(for s: DabSession) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return Self.folder.appendingPathComponent("\(f.string(from: s.start)).json")
    }

    private func save(_ s: DabSession) {
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(s).write(to: url(for: s))
        } catch {
            NSLog("Saving session failed: \(error)")
        }
    }

    private func load() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        sessions = files.filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(DabSession.self, from: Data(contentsOf: $0)) }
            .sorted { $0.start > $1.start }
    }
}
