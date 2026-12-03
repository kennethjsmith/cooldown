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
        if path.hasSuffix(".json") { return runSession(path) }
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
        // --trace: every reading with its countdown, with this same recording as the reference cooldown.
        let traceAll = args.contains("--trace")
        if traceAll {
            var p = DabProtocol.Parser()
            let pre = AlertEngine(prefs: prefs)
            var t0: Date?
            var curve: [(t: Double, f: Double)] = []
            for line in text.split(whereSeparator: \.isNewline).dropFirst() {
                let cols = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                guard cols.count >= 4, let date = local.date(from: cols[0]) ?? iso.date(from: cols[0]),
                      let raw = Data(hexString: cols[3]) else { continue }
                for f in p.feed(raw) {
                    guard case .temperature(let c) = f else { continue }
                    pre.ingest(date, celsius: c == 0 ? nil : c)
                    t0 = t0 ?? date
                    if let f = pre.tempF { curve.append((date.timeIntervalSince(t0!), f)) }
                }
            }
            engine.referenceCurve = curve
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
                if traceAll || lastPrint == nil || date.timeIntervalSince(lastPrint!) >= 10 || engine.lastAlert?.at == date {
                    lastPrint = date
                    let t = engine.tempF.map { String(format: "%5.0f°F", $0) } ?? "   --  "
                    let eta = engine.eta.map { String(format: "eta %5.1fs to %.0f", $0, engine.etaTargetF ?? 0) } ?? ""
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

extension Replay {
    /// A saved session (.json) fed back through the engine, ending with the GO going LOW. Readings the
    /// engine sets aside as "out of view" are marked `?`.
    static func runSession(_ path: String) -> Int32 {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = FileManager.default.contents(atPath: path), let s = try? dec.decode(DabSession.self, from: data) else {
            print("can't read session \(path)")
            return 2
        }
        let prefs = Prefs.shared
        let engine = AlertEngine(prefs: prefs)
        var now = 0.0
        engine.onCue = { a, _ in
            print(String(format: "  >>> %@ at %.1fs%@", a.rawValue.uppercased(), now, prefs.isEnabled(a) ? "" : " (sound off)"))
        }
        print("dab target \(prefs.dabTargetF)°F, dunk target \(prefs.dunkTargetF)°F, reminder \(prefs.reminderTargetF)°F")
        var wasLost = false
        func feed(_ t: Double, _ f: Double?) {
            now = t
            engine.ingest(s.start.addingTimeInterval(t), celsius: f.map { Int(Temp.c(fromF: $0).rounded()) })
            let lost = engine.lostSight
            if (lost != nil) != wasLost {
                wasLost = lost != nil
                print(String(format: "  --- %@ at %.1fs%@", wasLost ? "out of view" : "back in view", t,
                             lost.map { String(format: " (last trusted %.0f°F)", $0.fromF) } ?? f.map { String(format: " (%.0f°F)", $0) } ?? ""))
            }
            if let lost, let f { print(String(format: "%6.1fs ? read %.0f°F, estimating %.0f°F", t, f, lost.estimate(at: s.start.addingTimeInterval(t)))) }
        }
        // Short pauses are the GO not sending (it does that at its preset temps); sessions don't record LOW.
        for p in s.samples { feed(p.t, p.f) }
        for i in 1...6 { feed((s.samples.last?.t ?? 0) + Double(i) * 0.5, nil) }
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
