import Foundation

/// The numbers behind the detail window, for one session (the live one or a saved one).
struct DetailModel {
    typealias Sample = DabSession.Sample

    let session: DabSession
    let isLive: Bool
    /// Seconds into the session right now (live sessions only).
    let nowT: Double?
    /// The current reading (live and the GO showing a number).
    let nowF: Double?
    /// The estimate while the quartz is out of the GO's view (live only; `nowF` is nil then).
    let lostF: Double?
    /// Where the temperature is heading, from now (empty when there's nothing to project).
    let projection: [Sample]
    /// A previous full cooldown to compare against, aligned at its start.
    let ghost: DabSession?
    let cues: [DabSession.Cue]
    /// °F per second over the last few seconds (negative = cooling).
    let rate: Double?
    let dabF: Double
    let dunkF: Double
    /// nil when the reminder is off or not between the dunk temp and LOW.
    let reminderF: Double?
    let averages: Averages

    struct Averages {
        var count = 0
        var peak: Double?
        var peakToDab: Double?
        var dabToDunk: Double?
    }

    init(model: AppModel, session: DabSession, isLive: Bool, now: Date = Date()) {
        let prefs = model.prefs
        self.session = session
        self.isLive = isLive
        dabF = Double(prefs.dabTargetF)
        dunkF = Double(prefs.dunkTargetF)
        let r = Double(prefs.reminderTargetF)
        reminderF = prefs.reminderAlert && r < dunkF && r > AlertEngine.lowThresholdF ? r : nil
        cues = session.allCues

        if isLive {
            let t = now.timeIntervalSince(session.start)
            nowT = t
            nowF = model.engine.tempF
            let recent = session.samples.filter { $0.t >= (session.samples.last?.t ?? 0) - 6 }
            rate = Self.slope(recent)
            let ended = cues.contains { $0.alert == AlertEngine.Alert.takenOff.rawValue || $0.alert == AlertEngine.Alert.cooledToLow.rawValue }
            let lost = ended ? nil : model.engine.lostSight
            lostF = lost?.estimate(at: now)
            if let lost {
                // Out of view: the expected cooling, dotted on from the last reading that could be trusted.
                let t0 = lost.since.timeIntervalSince(session.start)
                let curve = lost.curve.map { Sample(t: t0 + $0.t, f: $0.f) }
                let floor = max(AlertEngine.lowThresholdF, min(dunkF, reminderF ?? dunkF) - 15)
                let end = curve.firstIndex { $0.f <= floor && $0.t >= t } ?? curve.count - 1
                projection = Array(curve.prefix(end + 1))
            } else if let f = nowF, !ended {
                let floor = max(AlertEngine.lowThresholdF, min(dunkF, reminderF ?? dunkF) - 15)
                projection = Self.project(from: Sample(t: t, f: f), reference: model.engine.referenceCurve.map { Sample(t: $0.t, f: $0.f) },
                                          recent: session.samples.filter { $0.t >= t - 8 }, floorF: floor)
            } else {
                projection = []
            }
        } else {
            nowT = nil
            nowF = nil
            lostF = nil
            rate = nil
            projection = []
        }

        ghost = model.history.sessions.first { $0 != session && model.isSmoothCooldown($0) }

        var a = Averages()
        // Real dabs only: heated clearly past the dab temp (the engine's own test for a fresh cycle).
        let saved = model.history.sessions.filter { $0 != session && ($0.peak?.f ?? 0) >= Double($0.dabTargetF) + 25 }
        a.count = saved.count
        if !saved.isEmpty { a.peak = saved.compactMap { $0.peak?.f }.reduce(0, +) / Double(saved.count) }
        let smooth = saved.filter { model.isSmoothCooldown($0) }
        let toDab = smooth.compactMap { $0.secondsFromPeak(to: Double($0.dabTargetF)) }
        if !toDab.isEmpty { a.peakToDab = toDab.reduce(0, +) / Double(toDab.count) }
        let dabToDunk: [Double] = smooth.compactMap { s in
            if let d = s.readyToDunk { return d }
            guard let a = s.secondsFromPeak(to: Double(s.dabTargetF)), let b = s.secondsFromPeak(to: Double(s.dunkTargetF)) else { return nil }
            return b - a
        }
        if !dabToDunk.isEmpty { a.dabToDunk = dabToDunk.reduce(0, +) / Double(dabToDunk.count) }
        averages = a
    }

    // MARK: Derived values

    func cue(_ a: AlertEngine.Alert) -> DabSession.Cue? { cues.last { $0.alert == a.rawValue } }

    var ending: DabSession.Cue? { cue(.takenOff) ?? cue(.cooledToLow) }

    var peak: Sample? { session.peak }

    /// Seconds from the peak to the dab cue (or to the first reading at the dab temp).
    var peakToDab: Double? {
        guard let p = peak else { return nil }
        if let c = cue(.ready) { return c.t - p.t }
        return session.secondsFromPeak(to: dabF)
    }

    /// Dab cue to dunk cue; while live and in between, the time so far.
    var dabToDunk: (seconds: Double, running: Bool)? {
        guard let ready = cue(.ready) else { return nil }
        if let dunk = cue(.dunk) { return (dunk.t - ready.t, false) }
        if isLive, let now = nowT, ending == nil { return (now - ready.t, true) }
        return nil
    }

    /// How much later (+) or sooner (−) than the comparison cooldown this one reached the current reading.
    var paceVsGhost: Double? {
        guard isLive, let now = nowT, let f = nowF, ending == nil, let g = ghost, let gp = g.peak,
              f < gp.f, let hit = g.samples.first(where: { $0.t >= gp.t && $0.f <= f }) else { return nil }
        return now - hit.t
    }

    /// Seconds from now until the projection reaches `f` (nil if it doesn't, or it's already there).
    func eta(to f: Double) -> Double? {
        guard let now = nowT, let current = nowF ?? lostF, current > f,
              let hit = projection.first(where: { $0.f <= f }) else { return nil }
        return max(0, hit.t - now)
    }

    /// Reading at `t` seconds, interpolated between samples.
    static func value(at t: Double, in samples: [Sample]) -> Double? {
        guard let first = samples.first, let last = samples.last, t >= first.t, t <= last.t else { return nil }
        guard let i = samples.firstIndex(where: { $0.t >= t }) else { return nil }
        if i == 0 { return samples[0].f }
        let a = samples[i - 1], b = samples[i]
        if b.t - a.t > 5 { return nil }  // a gap: the GO wasn't reading
        return a.f + (b.f - a.f) * (t - a.t) / max(0.001, b.t - a.t)
    }

    // MARK: Maths

    /// Least-squares slope in °F/s, or nil with too little to go on.
    static func slope(_ s: [Sample]) -> Double? {
        guard s.count >= 4, let first = s.first, let last = s.last, last.t - first.t >= 2 else { return nil }
        let mx = s.map(\.t).reduce(0, +) / Double(s.count), my = s.map(\.f).reduce(0, +) / Double(s.count)
        var num = 0.0, den = 0.0
        for p in s { num += (p.t - mx) * (p.f - my); den += (p.t - mx) * (p.t - mx) }
        return den > 0 ? num / den : nil
    }

    /// Where the temperature is heading: the reference cooldown slid along in time so it passes through
    /// the current reading (the same curve the countdown uses), or Newton's law of cooling fitted to the
    /// last few seconds when there's no reference or this dab is hotter than it.
    static func project(from now: Sample, reference: [Sample], recent: [Sample], floorF: Double) -> [Sample] {
        var out = [now]
        var from = now

        let cooling: ArraySlice<Sample> = {
            guard let peak = reference.indices.max(by: { reference[$0].f < reference[$1].f }) else { return [] }
            return reference[peak...]
        }()

        if cooling.first.map({ $0.f < now.f }) ?? true {
            // Above the reference (or none): Newton's law, dT/dt = -k (T - ambient), down to where the reference takes over.
            guard let slope = slope(recent), slope < -0.2 else { return [] }
            let ambient = 75.0
            let mean = recent.map(\.f).reduce(0, +) / Double(recent.count)
            guard mean > ambient + 20 else { return [] }
            let k = -slope / (mean - ambient)
            let stopF = max(floorF, cooling.first?.f ?? floorF)
            var dt = 0.0
            while dt < 900 {
                dt += 2
                let f = ambient + (now.f - ambient) * exp(-k * dt)
                out.append(Sample(t: now.t + dt, f: f))
                if f <= stopF { break }
            }
            guard let last = out.last, !cooling.isEmpty, last.f > floorF else { return out }
            from = last
        }

        // Slide the reference so its first reading at or below `from` lines up with `from`.
        guard let i = cooling.firstIndex(where: { $0.f <= from.f }) else { return out }
        let offset = from.t - cooling[i].t
        for p in cooling[i...] {
            out.append(Sample(t: p.t + offset, f: p.f))
            if p.f <= floorF { break }
        }
        return out
    }
}
