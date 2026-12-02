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

    struct Sample: Codable, Hashable {
        var t: Double
        var f: Double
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

    private let startThresholdF = 350.0
    private var lastReadingAt: Date?

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Cooldown/Sessions", isDirectory: true)
    }

    init() { load() }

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

    func mark(_ alert: AlertEngine.Alert, at date: Date) {
        guard current != nil else { return }
        switch alert {
        case .ready: current?.readyAt = date
        case .dunk: current?.dunkAt = date
        default: break
        }
    }

    func finish() {
        guard let s = current else { return }
        current = nil
        guard s.end.timeIntervalSince(s.start) >= 20, s.samples.count >= 10 else { return }
        save(s)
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
