import Foundation

/// Turns the raw temperature stream into a smoothed reading, a cooling estimate and the alerts:
/// "ready" when the quartz cools down through the dab target, "dunk" when it reaches the dunk target,
/// a "reminder" lower down, and then how the dunk window ended: the quartz was taken off (the reading
/// jumps straight to LOW) or it was left to cool in front of the GO until LOW.
///
/// A reading that falls faster than quartz can cool (or LOW while it's still hot) means the quartz was
/// moved out of the GO's view, not that it cooled: those readings are set aside, the temperature is
/// estimated until it's back, and no cooling alert fires on them ("moved-away" plays instead).
final class AlertEngine: ObservableObject {
    enum Alert: String {
        case ready, dunk, reminder
        case takenOff = "taken-off"
        case cooledToLow = "left-to-LOW"
        case movedAway = "moved-away"
        case backInView = "back-in-view"
    }

    /// The quartz is out of the GO's view mid-cooldown; where it probably is meanwhile.
    struct LostSight {
        /// The last reading that could be trusted.
        let since: Date
        let fromF: Double
        /// Expected cooling from there: seconds after `since`, °F.
        let curve: [(t: Double, f: Double)]

        func estimate(at date: Date) -> Double {
            let t = date.timeIntervalSince(since)
            guard let i = curve.firstIndex(where: { $0.t >= t }) else { return curve.last?.f ?? fromF }
            if i == 0 { return curve[0].f }
            let a = curve[i - 1], b = curve[i]
            return a.f + (b.f - a.f) * (t - a.t) / max(0.001, b.t - a.t)
        }
    }

    /// The GO's lowest reading is 95 °C (203 °F); anything cooler is reported as LOW (no reading).
    static let lowThresholdF = 203.0

    /// Smoothed reading in °F (median of the last 3 samples); nil when there's no live reading.
    @Published private(set) var tempF: Double?
    /// Seconds until the next armed target is reached, from the current cooling rate.
    @Published private(set) var eta: TimeInterval?
    @Published private(set) var etaTargetF: Double?
    /// Recent smoothed readings for the sparkline.
    @Published private(set) var trace: [(date: Date, f: Double)] = []
    @Published private(set) var lastAlert: (alert: Alert, at: Date)?
    @Published private(set) var peakF: Double?
    /// A dab is in progress: heated quartz seen and not yet taken off / cooled to LOW / abandoned.
    @Published private(set) var cycleActive = false
    /// Set while the quartz is out of view before the dunk cue (`tempF` is nil meanwhile).
    @Published private(set) var lostSight: LostSight?

    var onAlert: ((Alert) -> Void)?
    /// Every cue reached, including ones whose sound is switched off (for history).
    var onCue: ((Alert, Date) -> Void)?
    /// A previous session's cooling curve (seconds, °F), used for the countdown when it covers the range.
    var referenceCurve: [(t: Double, f: Double)] = [] { didSet { forgetAlignment() } }
    /// Where the reference cooldown sits in wall time: the moment of its t = 0, slid so that the curve passes
    /// through the current reading. The GO reports whole °C, so a reading only says something new at the moment
    /// it steps down; the alignment is measured at those steps and eased between them. Countdowns and the
    /// graph's projection hang off this, so they tick a second per second instead of jumping with each step.
    private(set) var referenceStart: Date?
    private var lastStepF: Double?
    /// The time the Newton fit expects to reach the countdown's target (no reference to follow), eased.
    private var fitHit: (target: Double, at: Date)?
    /// When the countdown expects to reach its target. The GO goes quiet for about 4 s as it reaches one of its
    /// presets, so the countdown also ticks by the clock (`tickETA`) rather than only as readings arrive.
    private var etaAt: Date?
    private var etaTicker: Timer?

    private let prefs: Prefs
    private var window: [Double] = []
    private var readyArmed = false
    private var dunkArmed = false
    private var readyBelow = 0
    private var dunkBelow = 0
    private var reminderArmed = false
    private var reminderBelow = 0
    /// Open from the dunk alert until the quartz is taken off or cools to LOW.
    private(set) var dunkWindowOpen = false
    private var lastDunkAt: Date?
    /// Unsmoothed readings from the last few seconds, to tell "taken off" from "cooled to LOW".
    private var recentRaw: [(date: Date, f: Double)] = []
    private var lowFrames = 0
    private var heldAfterLow = false
    /// A reading this hot shortly before LOW means the quartz was moved away, not that it cooled
    /// (cooling in place creeps down to 203 °F first, at under 1 °F/s).
    private let takenOffMinF = 212.0
    private var lastReadingAt: Date?
    /// The last trusted raw reading, which the next one has to be plausible against.
    private var anchor: (date: Date, f: Double)?
    /// Expected cooling from `anchor`, worked out only when a reading looks wrong or after a pause.
    private var anchorCurve: [(t: Double, f: Double)]?
    private var suspectFrames = 0
    private var lostAnnounced = false
    private var lastMovedAwayAt: Date?
    private var armedAt: Date?
    private let armMargin = 25.0  // must be this far above a target before crossing it counts
    private let traceSeconds: TimeInterval = 240

    init(prefs: Prefs) {
        self.prefs = prefs
        etaTicker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tickETA() }
    }

    deinit { etaTicker?.invalidate() }

    var dabF: Double { Double(prefs.dabTargetF) }
    var dunkF: Double { Double(prefs.dunkTargetF) }
    var reminderF: Double { Double(prefs.reminderTargetF) }

    func ingest(_ date: Date, celsius: Int?) {
        guard let c = celsius else {
            window.removeAll()
            tempF = nil
            eta = nil
            forgetAlignment()
            lowFrames += 1
            heldAfterLow = false
            if lowFrames == 2 { reachedLow(date) }  // two in a row (~1 s), so a single dropout doesn't count
            // The GO pauses for ~4 s by itself at its preset temps, so LOW only counts as "moved away" after 6 s.
            if lowFrames >= 12, lostSight != nil { announceMovedAway(date) }
            if lostSight != nil { objectWillChange.send() }  // the estimate moves on
            if let last = lastReadingAt, date.timeIntervalSince(last) > 90 { resetCycle() }
            updateCycleActive()
            return
        }
        // One reading in the middle of LOW is the GO catching something on the quartz's way out (or in): wait for
        // a second in a row (~0.5 s) before showing a temperature again.
        if lowFrames >= 2, !heldAfterLow {
            heldAfterLow = true
            return
        }
        heldAfterLow = false
        lowFrames = 0
        let raw = Temp.f(fromC: Double(c))
        guard plausible(raw, at: date) else {
            // Fell faster than quartz cools: the GO is looking at something else. One frame could be a glitch.
            suspectFrames += 1
            if suspectFrames == 2 { droppedOut(date) }
            if suspectFrames >= 2, lostSight != nil { announceMovedAway(date) }
            if lostSight != nil { objectWillChange.send() }  // the estimate moves on
            if let last = lastReadingAt, date.timeIntervalSince(last) > 90 { resetCycle() }
            updateCycleActive()
            return
        }
        suspectFrames = 0
        var regained = false
        if lostSight != nil {  // back in view: carry on from here
            regained = lostAnnounced  // only worth saying if "moved away" was said
            lostSight = nil
            lostAnnounced = false
            window.removeAll()
            forgetAlignment()
        }
        anchor = (date, raw)
        anchorCurve = nil
        lastReadingAt = date
        recentRaw.append((date, raw))
        recentRaw.removeAll { date.timeIntervalSince($0.date) > 4 }
        window.append(raw)
        if window.count > 3 { window.removeFirst() }
        let t = window.sorted()[window.count / 2]
        tempF = t

        trace.append((date, t))
        if let first = trace.first, date.timeIntervalSince(first.date) > traceSeconds {
            trace.removeAll { date.timeIntervalSince($0.date) > traceSeconds }
        }

        // Arm: being clearly above a target means the next downward crossing is an alert.
        if t >= dabF + armMargin {
            if !readyArmed { peakF = nil; armedAt = date }  // a fresh heat cycle
            readyArmed = true
            dunkArmed = true
            closeDunkWindow()
        } else if t >= dunkF + armMargin, !dunkArmed, !dunkWindowOpen, lastDunkAt.map({ date.timeIntervalSince($0) > 120 }) ?? true {
            dunkArmed = true
        }
        peakF = max(peakF ?? t, t)

        // Fire on two consecutive smoothed readings at or below the target.
        if readyArmed {
            readyBelow = t <= dabF ? readyBelow + 1 : 0
            if readyBelow >= 2 {
                readyArmed = false
                readyBelow = 0
                // Missed the window (e.g. stopped aiming and came back already at dunk temp): skip straight to dunk.
                if t > dunkF { fire(.ready, date) }
            }
        }
        if dunkArmed, !readyArmed {
            dunkBelow = t <= dunkF ? dunkBelow + 1 : 0
            if dunkBelow >= 2 {
                dunkArmed = false
                dunkBelow = 0
                fire(.dunk, date)
            }
        }
        if reminderArmed {
            reminderBelow = t <= reminderF ? reminderBelow + 1 : 0
            if reminderBelow >= 2 {
                reminderArmed = false
                reminderBelow = 0
                fire(.reminder, date)
            }
        }
        // Back in view, unless a cooling cue just spoke for it (it came back already at a target).
        if regained, lastAlert?.at != date { fire(.backInView, date) }
        updateETA(now: date, t: t)
        updateCycleActive()
    }

    private func updateCycleActive() {
        let active = readyArmed || dunkArmed || dunkWindowOpen
        if active != cycleActive { cycleActive = active }
    }

    /// The GO has reported LOW for ~1 s. Decide how the dunk window ended.
    private func reachedLow(_ date: Date) {
        defer { recentRaw.removeAll() }
        let before = recentRaw.filter { date.timeIntervalSince($0.date) <= 4 }
        guard let last = before.last?.f else { return }
        let takenOff = (before.map(\.f).max() ?? 0) >= takenOffMinF
        if dunkWindowOpen {
            closeDunkWindow()
            fire(takenOff ? .takenOff : .cooledToLow, date)
        } else if takenOff, dunkArmed, !readyArmed, last <= dunkF + 5 {
            // Pulled right as the GO showed the dunk temp; the Mac's alert lags it by about a second.
            dunkArmed = false
            dunkBelow = 0
            lastDunkAt = date
            fire(.takenOff, date)
        } else if readyArmed || dunkArmed {
            beginLostSight()
        }
    }

    // MARK: Out of view

    /// Whether `raw` could follow the last trusted reading. Loading the dab pulls the reading down by
    /// ~20 °F at once and up to ~10 °F/s for a few seconds; past that, cooling follows the expected curve.
    private func plausible(_ raw: Double, at date: Date) -> Bool {
        guard let a = anchor, readyArmed || dunkArmed || dunkWindowOpen else { return true }
        let dt = date.timeIntervalSince(a.date)
        let expected = dt <= 2 ? a.f : LostSight(since: a.date, fromF: a.f, curve: expectedCurve()).estimate(at: date)
        return raw >= expected - 30 - 5 * min(dt, 8) - 0.35 * (a.f - expected)
    }

    /// Where the quartz should be heading from the last trusted reading: the reference cooldown slid to
    /// pass through it, else the cooling rate just before, else a typical rate.
    private func expectedCurve() -> [(t: Double, f: Double)] {
        if let c = anchorCurve { return c }
        guard let a = anchor else { return [] }
        typealias Sample = DabSession.Sample
        let recent = trace.filter { a.date.timeIntervalSince($0.date) <= 8 }
            .map { Sample(t: $0.date.timeIntervalSince(a.date), f: $0.f) }
        var curve = DetailModel.project(from: Sample(t: 0, f: a.f), reference: referenceCurve.map { Sample(t: $0.t, f: $0.f) },
                                        recent: recent, floorF: Self.lowThresholdF).map { (t: $0.t, f: $0.f) }
        if curve.count < 2 {
            let ambient = 75.0, k = 0.005
            curve = stride(from: 0.0, through: 600, by: 2).map { (t: $0, f: ambient + (a.f - ambient) * exp(-k * $0)) }
        }
        anchorCurve = curve
        return curve
    }

    /// Two readings in a row far below anything the quartz could have cooled to.
    private func droppedOut(_ date: Date) {
        guard let a = anchor else { return }
        window.removeAll()
        tempF = nil
        eta = nil
        if dunkWindowOpen {
            closeDunkWindow()
            fire(.takenOff, date)
        } else if dunkArmed, !readyArmed, a.f <= dunkF + 5 {
            // Pulled right at the dunk temp, as in `reachedLow`.
            dunkArmed = false
            dunkBelow = 0
            lastDunkAt = date
            fire(.takenOff, date)
        } else if readyArmed || dunkArmed {
            beginLostSight()
        }
    }

    private func beginLostSight() {
        guard lostSight == nil, let a = anchor else { return }
        lostSight = LostSight(since: a.date, fromF: a.f, curve: expectedCurve())
        readyBelow = 0
        dunkBelow = 0
    }

    /// Plays "moved away" once per time out of view (not while the quartz is still being put in place).
    private func announceMovedAway(_ date: Date) {
        guard !lostAnnounced, let armed = armedAt, date.timeIntervalSince(armed) >= 3 else { return }
        lostAnnounced = true
        if let last = lastMovedAwayAt, date.timeIntervalSince(last) < 10 { return }
        lastMovedAwayAt = date
        fire(.movedAway, date)
    }

    private func clearSight() {
        anchor = nil
        anchorCurve = nil
        suspectFrames = 0
        lostAnnounced = false
        if lostSight != nil { lostSight = nil }
    }

    private func closeDunkWindow() {
        dunkWindowOpen = false
        reminderArmed = false
        reminderBelow = 0
    }

    /// The Bluetooth link dropped (e.g. the GO switched itself off). Not the same as LOW.
    func linkLost() {
        window.removeAll()
        recentRaw.removeAll()
        lowFrames = 0
        tempF = nil
        eta = nil
        forgetAlignment()
        closeDunkWindow()
        clearSight()
        updateCycleActive()
    }

    /// Clears the alert state, e.g. after the targets change.
    func resetCycle() {
        readyArmed = false
        dunkArmed = false
        readyBelow = 0
        dunkBelow = 0
        closeDunkWindow()
        lowFrames = 0
        recentRaw.removeAll()
        clearSight()
        eta = nil
        etaTargetF = nil
        forgetAlignment()
        updateCycleActive()
    }

    private func fire(_ a: Alert, _ at: Date) {
        lastAlert = (a, at)
        if a == .dunk {
            lastDunkAt = at
            dunkWindowOpen = true
            reminderArmed = reminderF < dunkF && reminderF > Self.lowThresholdF
            reminderBelow = 0
        }
        onCue?(a, at)
        if prefs.isEnabled(a) { onAlert?(a) }
    }

    /// Readings from the last `seconds`, for rate estimates.
    func recent(_ seconds: TimeInterval, now: Date = Date()) -> [(date: Date, f: Double)] {
        trace.filter { now.timeIntervalSince($0.date) <= seconds }
    }

    private func tickETA() {
        let now = Date()
        // Only while readings are current (a replayed recording carries its own, older dates).
        guard eta != nil, let at = etaAt, let last = lastReadingAt, abs(now.timeIntervalSince(last)) < 8 else { return }
        eta = max(0, at.timeIntervalSince(now))
    }

    /// The reference session from its peak on.
    private var referenceCooling: ArraySlice<(t: Double, f: Double)> {
        guard let peak = referenceCurve.indices.max(by: { referenceCurve[$0].f < referenceCurve[$1].f }) else { return [] }
        return referenceCurve[peak...]
    }

    private func forgetAlignment() {
        referenceStart = nil
        lastStepF = nil
        fitHit = nil
    }

    /// Slides the reference cooldown to pass through the reading `t` (see `referenceStart`).
    private func updateAlignment(now: Date, t: Double) {
        let cooling = referenceCooling
        // Hotter than the reference ever was: nothing to line up with yet.
        guard let top = cooling.first, top.f >= t, let at = cooling.first(where: { $0.f <= t })?.t else {
            referenceStart = nil
            lastStepF = nil
            return
        }
        let measured = now.addingTimeInterval(-at)
        // A new low is the moment the reference first read this too. (Flickering back and forth between two
        // values on the way says nothing; a reading well above the low means it's being heated again.)
        guard let current = referenceStart, let low = lastStepF, t <= low + 4 else {
            referenceStart = measured
            lastStepF = t
            return
        }
        guard t < low else { return }
        lastStepF = t
        let off = measured.timeIntervalSince(current)
        referenceStart = abs(off) > 6 ? measured : current.addingTimeInterval(off * 0.4)
    }

    /// The countdown: along the reference cooldown where there is one, otherwise Newton's law of cooling,
    /// dT/dt = -k (T - ambient), fitted to the last ~8 s of readings.
    private func updateETA(now: Date, t: Double) {
        updateAlignment(now: now, t: t)
        let target: Double? = readyArmed ? dabF : (dunkArmed ? dunkF : (reminderArmed ? reminderF : nil))
        etaTargetF = target
        guard let target, t > target else { eta = nil; fitHit = nil; return }
        if let start = referenceStart, let hit = referenceCooling.first(where: { $0.f <= target })?.t {
            fitHit = nil
            etaAt = start.addingTimeInterval(hit)
            eta = max(0, start.addingTimeInterval(hit).timeIntervalSince(now))
            return
        }
        let recent = trace.filter { now.timeIntervalSince($0.date) <= 8 }
        guard recent.count >= 6, let first = recent.first,
              now.timeIntervalSince(first.date) >= 4 else { eta = nil; return }
        // Least-squares slope (°F/s).
        let xs = recent.map { $0.date.timeIntervalSince(first.date) }
        let ys = recent.map { $0.f }
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        var num = 0.0, den = 0.0
        for (x, y) in zip(xs, ys) { num += (x - mx) * (y - my); den += (x - mx) * (x - mx) }
        guard den > 0 else { eta = nil; return }
        let slope = num / den
        let ambient = 75.0
        guard slope < -0.2, my > ambient + 20, target > ambient + 5 else { eta = nil; return }
        let k = -slope / (my - ambient)
        let seconds = log((t - ambient) / (target - ambient)) / k
        guard seconds.isFinite, seconds >= 0, seconds < 900 else { eta = nil; fitHit = nil; return }
        // Each fit moves the estimate a little; ease towards it rather than showing every wobble.
        var at = now.addingTimeInterval(seconds)
        if let h = fitHit, h.target == target {
            let off = at.timeIntervalSince(h.at)
            if abs(off) <= 12 { at = h.at.addingTimeInterval(off * 0.2) }
        }
        fitHit = (target, at)
        etaAt = at
        eta = max(0, at.timeIntervalSince(now))
    }
}
