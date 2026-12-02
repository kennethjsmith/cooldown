import Foundation

/// `Cooldown --replay <session.csv> [--save]` feeds a recording (time,temp_c,temp_f,raw_hex — as written
/// by tools/session.py) through the real parser and alert engine, printing what the app would have done.
/// With --save the result is also stored in History.
enum Replay {
    static func run(_ args: [String]) -> Int32 {
        guard let path = args.first(where: { !$0.hasPrefix("--") }),
              let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            print("usage: Cooldown --replay <session.csv> [--save]")
            return 2
        }
        let prefs = Prefs.shared
        let engine = AlertEngine(prefs: prefs)
        let history = History()
        var parser = DabProtocol.Parser()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withFractionalSeconds]
        let local = DateFormatter()
        local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        var start: Date?
        var lastPrint: Date?
        var frames = 0, bad = 0

        engine.onAlert = { a in
            print("  >>> ALERT \(a.rawValue.uppercased())")
        }
        var wasActive = false
        print("dab target \(prefs.dabTargetF)°F, dunk target \(prefs.dunkTargetF)°F")
        local.locale = Locale(identifier: "en_US_POSIX")
        for line in text.split(whereSeparator: \.isNewline).dropFirst() {
            let cols = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 4, let date = local.date(from: cols[0]) ?? iso.date(from: cols[0]),
                  let raw = Data(hexString: cols[3]) else { continue }
            start = start ?? date
            let parsed = parser.feed(raw)
            if parsed.isEmpty { bad += 1 }
            for f in parsed {
                guard case .temperature(let c) = f else { continue }
                frames += 1
                let before = engine.lastAlert?.at
                engine.ingest(date, celsius: c == 0 ? nil : c)
                if engine.cycleActive != wasActive {
                    wasActive = engine.cycleActive
                    print(String(format: "  --- dab %@ at %.1fs (GO beeps %@)", wasActive ? "started" : "over",
                                 date.timeIntervalSince(start ?? date), wasActive ? "off" : "back on"))
                }
                if engine.lastAlert?.at != before, let a = engine.lastAlert { history.mark(a.alert, at: a.at, f: engine.tempF) }
                history.ingest(date, f: engine.tempF, prefs: prefs)
                let elapsed = date.timeIntervalSince(start!)
                if lastPrint == nil || date.timeIntervalSince(lastPrint!) >= 10 || engine.lastAlert?.at == date {
                    lastPrint = date
                    let t = engine.tempF.map { String(format: "%5.0f°F", $0) } ?? "   --  "
                    let eta = engine.eta.map { String(format: "eta %3.0fs to %.0f", $0, engine.etaTargetF ?? 0) } ?? ""
                    print(String(format: "%6.1fs ", elapsed) + "\(t)  \(eta)")
                }
            }
        }
        print("frames \(frames), unparsed rows \(bad)")
        if args.contains("--save") {
            history.finish()
            print(history.sessions.first.map { "saved session starting \($0.start), ready \($0.readyAt?.description ?? "-"), dunk \($0.dunkAt?.description ?? "-")" } ?? "nothing saved")
        }
        return 0
    }
}

extension Data {
    init?(hexString: String) {
        let s = hexString.filter { !$0.isWhitespace }
        guard s.count % 2 == 0 else { return nil }
        var d = Data(capacity: s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            d.append(b)
            i = j
        }
        self = d
    }
}
