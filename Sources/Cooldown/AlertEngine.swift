import Foundation

/// Turns the raw temperature stream into a smoothed reading, a cooling estimate and the alerts:
/// "ready" when the quartz cools down through the dab target, "dunk" when it reaches the dunk target,
/// a "reminder" lower down, and then how the dunk window ended: the quartz was taken off (the reading
/// jumps straight to LOW) or it was left to cool in front of the GO until LOW.
final class AlertEngine: ObservableObject {
    enum Alert: String {
        case ready, dunk, reminder
        case takenOff = "taken-off"
        case cooledToLow = "left-to-LOW"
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

    var onAlert: ((Alert) -> Void)?
    /// Every cue reached, including ones whose sound is switched off (for history).
    var onCue: ((Alert, Date) -> Void)?
    /// A previous session's cooling curve (seconds, °F), used for the countdown when it covers the range.
    var referenceCurve: [(t: Double, f: Double)] = []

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
    /// A reading this hot shortly before LOW means the quartz was moved away, not that it cooled
    /// (cooling in place creeps down to 203 °F first, at under 1 °F/s).
    private let takenOffMinF = 212.0
    private var lastReadingAt: Date?
    private let armMargin = 25.0  // must be this far above a target before crossing it counts
    private let traceSeconds: TimeInterval = 240

    init(prefs: Prefs) { self.prefs = prefs }

    var dabF: Double { Double(prefs.dabTargetF) }
    var dunkF: Double { Double(prefs.dunkTargetF) }
    var reminderF: Double { Double(prefs.reminderTargetF) }

    func ingest(_ date: Date, celsius: Int?) {
        guard let c = celsius else {
            window.removeAll()
            tempF = nil
            eta = nil
            lowFrames += 1
            if lowFrames == 2 { reachedLow(date) }  // two in a row (~1 s), so a single dropout doesn't count
            if let last = lastReadingAt, date.timeIntervalSince(last) > 90 { resetCycle() }
            updateCycleActive()
            return
        }
        lowFrames = 0
        lastReadingAt = date
        let raw = Temp.f(fromC: Double(c))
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
            if !readyArmed { peakF = nil }  // a fresh heat cycle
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
        }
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
        closeDunkWindow()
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
        eta = nil
        etaTargetF = nil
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

    /// Time the reference session took to cool from `from` to `to`, if it covers both.
    private func curveETA(from: Double, to: Double) -> TimeInterval? {
        guard let peak = referenceCurve.indices.max(by: { referenceCurve[$0].f < referenceCurve[$1].f }) else { return nil }
        let cooling = referenceCurve[peak...]
        guard let a = cooling.first(where: { $0.f <= from }), let b = cooling.first(where: { $0.f <= to }),
              b.t >= a.t else { return nil }
        return b.t - a.t
    }

    /// Newton's law of cooling, dT/dt = -k (T - ambient), fitted to the last ~8 s of readings.
    private func updateETA(now: Date, t: Double) {
        let target: Double? = readyArmed ? dabF : (dunkArmed ? dunkF : (reminderArmed ? reminderF : nil))
        etaTargetF = target
        guard let target, t > target else { eta = nil; return }
        if let fromHistory = curveETA(from: t, to: target) { eta = fromHistory; return }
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
        eta = seconds.isFinite && seconds >= 0 && seconds < 900 ? seconds : nil
    }
}
