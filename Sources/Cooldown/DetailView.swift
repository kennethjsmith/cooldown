import Charts
import SwiftUI

/// The time under the pointer in the detail chart. Kept apart from the model so moving the mouse
/// redraws only the chart.
final class DetailHover: ObservableObject {
    @Published var t: Double?
    /// The pointer is close to the live reading's marker, which glows.
    @Published var nearNow = false
}

/// The detail window: a big graph of the current (or a saved) cooldown with the numbers around it.
struct DetailView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var hover: DetailHover

    var body: some View {
        GeometryReader { geo in
            // Everything scales with the window, so full screen on a TV reads from across the room.
            let scale = min(max(min(geo.size.width / 1000, geo.size.height / 600), 0.85), 2.4)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                content(scale: scale, now: context.date)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(Color(red: 0.05, green: 0.055, blue: 0.065).opacity(0.5))  // tint over the window's glass
        .environment(\.colorScheme, .dark)
        .textCase(.lowercase)  // the whole window is set in lowercase
    }

    // MARK: Which session

    private struct Selection {
        let session: DabSession
        let live: Bool
    }

    /// -1 = the live session.
    private var index: Int { model.ui.detailIndex ?? (model.history.current != nil ? -1 : 0) }
    private var lowestIndex: Int { model.history.current != nil ? -1 : 0 }

    private var selection: Selection? {
        if index == -1, let c = model.history.current { return Selection(session: c, live: true) }
        let sessions = model.history.sessions
        if sessions.indices.contains(index) { return Selection(session: sessions[index], live: false) }
        if let c = model.history.current { return Selection(session: c, live: true) }
        return sessions.first.map { Selection(session: $0, live: false) }
    }

    private func go(_ i: Int) {
        let clamped = min(max(i, lowestIndex), model.history.sessions.count - 1)
        model.ui.detailIndex = clamped == lowestIndex ? nil : clamped
    }

    // MARK: Layout

    @ViewBuilder private func content(scale s: CGFloat, now: Date) -> some View {
        let sel = selection
        VStack(alignment: .leading, spacing: 16 * s) {
            header(s, sel)
            if let sel {
                let d = DetailModel(model: model, session: sel.session, isLive: sel.live, now: now)
                HStack(alignment: .top, spacing: 28 * s) {
                    DetailChart(d: d, hover: hover, scale: s, celsius: model.prefs.showCelsius,
                                color: { model.zone(forF: $0).color }, zoneName: { model.zone(forF: $0).name })
                    DetailSidebar(d: d, scale: s, now: now)
                        .frame(width: 290 * s)
                }
            } else {
                Spacer()
                VStack(spacing: 10 * s) {
                    Image(systemName: "chart.xyaxis.line").font(.system(size: 40 * s)).foregroundStyle(.tertiary)
                    Text("Heat your quartz and aim the GO at it.").font(.system(size: 20 * s, weight: .medium))
                    Text("The graph fills in as it cools, and every dab is kept here to look back on.")
                        .font(.system(size: 14 * s)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(.horizontal, 28 * s)
        .padding(.top, 6)  // the window buttons' strip is already left clear
        .padding(.bottom, 22 * s)
    }

    private func header(_ s: CGFloat, _ sel: Selection?) -> some View {
        HStack(spacing: 7 * s) {
            // The app's mark and name, then where the readings come from.
            CooldownMark().frame(width: 18 * s, height: 18 * s)
            Text("Cooldown")
                .font(.system(size: 15 * s, weight: .semibold))
                .padding(.trailing, 7 * s)
            Circle().fill(model.device.isConnected ? Color.green : Color.orange).frame(width: 6 * s, height: 6 * s)
            Text(model.device.isDemo ? "Demo" : (model.device.isConnected ? "Dab Rite GO" : "Not connected"))
                .font(.system(size: 12 * s, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            if let sel {
                Button { go(index + 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(index >= model.history.sessions.count - 1)
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .help("Older dab (←)")
                Group {
                    if sel.live {
                        HStack(spacing: 6 * s) {
                            Circle().fill(Color.red).frame(width: 8 * s, height: 8 * s)
                            Text("LIVE").font(.system(size: 13 * s, weight: .bold))
                        }
                    } else {
                        Text(sel.session.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))
                            .font(.system(size: 14 * s, weight: .medium))
                            .monospacedDigit()
                    }
                }
                .frame(minWidth: 150 * s)
                Button { go(index - 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(index <= lowestIndex)
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .help(model.history.current != nil ? "Newer dab, then live (→)" : "Newer dab (→)")
            }
        }
        .buttonStyle(.borderless)
        .font(.system(size: 14 * s, weight: .semibold))
    }
}

// MARK: Chart

/// The live graph's time axis, kept from one redraw to the next (see `DetailChart.xMax`).
final class DetailAxis {
    static let shared = DetailAxis()
    var session: Date?
    var xMax = 0.0
}

struct DetailChart: View {
    let d: DetailModel
    private var axis: DetailAxis { .shared }  // one detail window
    @ObservedObject var hover: DetailHover
    let scale: CGFloat
    let celsius: Bool
    let color: (Double) -> Color
    /// What that colour means ("Too hot", "Dab temp"…), shown beside it in the hover card.
    let zoneName: (Double) -> String

    private typealias Sample = DabSession.Sample

    private func y(_ f: Double) -> Double { celsius ? Temp.c(fromF: f) : f }

    /// The live trace split where its colour (zone) changes or the GO stopped reading, thinned for speed.
    private var segments: [(id: Int, color: Color, points: [Sample])] {
        let all = d.session.samples
        let step = max(1, all.count / 700)
        var samples = stride(from: 0, to: all.count, by: step).map { all[$0] }
        if let last = all.last, samples.last != last { samples.append(last) }
        var out: [(id: Int, color: Color, points: [Sample])] = []
        var current: [Sample] = []
        var currentColor: Color?
        for p in samples {
            let c = color(p.f)
            if let last = current.last, p.t - last.t > DabSession.gapSeconds {  // a gap: break the line
                out.append((out.count, currentColor ?? c, current))
                current = []
            } else if let cc = currentColor, cc != c, !current.isEmpty {
                current.append(p)  // join the next segment to this one
                out.append((out.count, cc, current))
                current = []
            }
            current.append(p)
            currentColor = c
        }
        if !current.isEmpty { out.append((out.count, currentColor ?? .white, current)) }
        return out
    }

    private var xMax: Double {
        var m = max(60, d.session.samples.last?.t ?? 0)
        if let p = d.projection.last { m = max(m, p.t) }
        if let n = d.nowT, d.nowF != nil || d.lostF != nil { m = max(m, n) }
        guard d.isLive else { return m + 6 }
        // Live, the end of the graph is an estimate that keeps shifting by a second or two. The axis takes
        // whole steps and keeps the one it has until the estimate has clearly outgrown or left it.
        let want = m + 6
        if axis.session == d.session.start, want <= axis.xMax, want >= axis.xMax - 50 { return axis.xMax }
        axis.session = d.session.start
        axis.xMax = (want / 30).rounded(.up) * 30
        return axis.xMax
    }

    private var ghostPoints: [Sample] {
        guard let g = d.ghost else { return [] }
        let pts = g.samples.filter { $0.t <= xMax }
        let step = max(1, pts.count / 300)
        return stride(from: 0, to: pts.count, by: step).map { pts[$0] }
    }

    private var yStride: Double { celsius ? 25 : 50 }

    private var yDomain: ClosedRange<Double> {
        var fs = d.session.samples.map(\.f) + d.projection.map(\.f) + ghostPoints.map(\.f) + [d.dabF + 30, d.dunkF]
        if let r = d.reminderF { fs.append(r) }
        let lo = y((fs.min() ?? d.dunkF) - 12), hi = y((fs.max() ?? d.dabF) + 25)
        return (floor(lo / yStride) * yStride)...(ceil(hi / yStride) * yStride)
    }

    private var xStride: Double {
        [15.0, 30, 60, 120, 300].first { xMax / $0 <= 9 } ?? 600
    }

    var body: some View {
        let domain = yDomain
        Chart {
            targetMarks
            ghostMarks
            gapMarks
            liveMarks
            projectionMarks
            cueMarks
            nowMarks
            hoverMarks
        }
        .chartXScale(domain: 0...xMax)
        .chartYScale(domain: domain)
        .chartXAxis {
            AxisMarks(values: Array(stride(from: 0, through: xMax - xStride * 0.4, by: xStride))) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6)).foregroundStyle(Color.white.opacity(0.08))
                AxisTick().foregroundStyle(Color.white.opacity(0.2))
                AxisValueLabel {
                    if let t = v.as(Double.self) { Text(clock(t)).font(.system(size: 11 * scale)).monospacedDigit() }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .stride(by: yStride)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6)).foregroundStyle(Color.white.opacity(0.08))
            }
            // The scale, minus any number a target's own would sit on top of.
            AxisMarks(position: .leading, values: scaleValues(domain)) { v in
                AxisValueLabel {
                    if let f = v.as(Double.self) { Text("\(Int(f))°").font(.system(size: 11 * scale)).monospacedDigit() }
                }
            }
            // Each target's temperature, in its colour, on the scale itself.
            AxisMarks(position: .leading, values: targets.map { y($0.f) }) { v in
                AxisValueLabel {
                    if v.index < targets.count {
                        let t = targets[v.index]
                        Text("\(Int(y(t.f).rounded()))°").font(.system(size: 11 * scale, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(t.color)
                    }
                }
            }
            AxisMarks(position: .trailing, values: targets.map { y($0.f) }) { v in
                AxisValueLabel {
                    if v.index < targets.count {
                        // Dunk sits just above its line and the reminder just below, so close targets don't collide.
                        let t = targets[v.index]
                        Text(t.label).font(.system(size: 9.5 * scale, weight: .bold)).tracking(0.4)
                            .foregroundStyle(t.color)
                            .textCase(t.label == "DAB" ? nil : .lowercase)  // DAB keeps its capitals
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                let plot = proxy.plotFrame.map { geo[$0] } ?? .zero
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let p):
                                let x = p.x - plot.minX
                                if x >= 0, x <= plot.width, let t: Double = proxy.value(atX: x) { hover.t = max(0, t) } else { hover.t = nil }
                                var near = false
                                if let nt = d.nowT, let nf = d.nowF ?? d.lostF,
                                   let mx = proxy.position(forX: nt), let my = proxy.position(forY: y(nf)) {
                                    near = hypot(p.x - plot.minX - mx, p.y - plot.minY - my) <= 70 * scale
                                }
                                if hover.nearNow != near { hover.nearNow = near }
                            case .ended:
                                hover.t = nil
                                if hover.nearNow { hover.nearNow = false }
                            }
                        }
                    if let t = hover.t, let x = proxy.position(forX: t) {
                        hoverCard(t)
                            .fixedSize()
                            .alignmentGuide(.leading) { dim in
                                let px = plot.minX + x
                                return px > plot.minX + plot.width * 0.62 ? -(px - dim.width - 14) : -(px + 14)
                            }
                            .alignmentGuide(.top) { _ in -(plot.minY + 8) }
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    // MARK: Marks

    @ChartContentBuilder private var targetMarks: some ChartContent {
        RectangleMark(xStart: .value("t", 0), xEnd: .value("t", xMax),
                      yStart: .value("°", y(d.dabF - 20)), yEnd: .value("°", y(d.dabF + 20)))
            .foregroundStyle(AppModel.Zone.ready.color.opacity(0.07))
        ForEach(targets, id: \.label) { target in
            RuleMark(y: .value("°", y(target.f)))
                .foregroundStyle(target.color.opacity(0.75))
                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
        }
    }

    /// The dashed target lines: named in the right-hand margin, their temperatures coloured on the scale.
    private var targets: [(label: String, f: Double, color: Color)] {
        var t = [("DAB", d.dabF, AppModel.Zone.ready.color), ("DUNK", d.dunkF, AppModel.Zone.dunk.color)]
        if let r = d.reminderF { t.append(("REMINDER", r, AppModel.Zone.dunk.color.opacity(0.65))) }
        // The GO's floor, when the graph reaches down to it.
        if y(AlertEngine.lowThresholdF) >= yDomain.lowerBound { t.append(("LOW", AlertEngine.lowThresholdF, Color.orange.opacity(0.8))) }
        return t
    }

    private func scaleValues(_ domain: ClosedRange<Double>) -> [Double] {
        let marked = targets.map { y($0.f) }
        return stride(from: domain.lowerBound, through: domain.upperBound, by: yStride).filter { v in
            !marked.contains { abs($0 - v) < yStride * 0.3 }
        }
    }

    @ChartContentBuilder private var ghostMarks: some ChartContent {
        ForEach(ghostPoints, id: \.t) { p in
            LineMark(x: .value("t", p.t), y: .value("°", y(p.f)), series: .value("line", "ghost"))
                .foregroundStyle(Color.white.opacity(0.22))
                .lineStyle(StrokeStyle(lineWidth: 2 * scale, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
        }
    }

    @ChartContentBuilder private var liveMarks: some ChartContent {
        ForEach(segments, id: \.id) { seg in
            ForEach(seg.points, id: \.t) { p in
                LineMark(x: .value("t", p.t), y: .value("°", y(p.f)), series: .value("line", "live\(seg.id)"))
                    .foregroundStyle(seg.color)
                    .lineStyle(StrokeStyle(lineWidth: 3.2 * scale, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
        }
    }

    /// Stretches with no readings (the quartz out of the GO's view), bridged with a dotted line.
    private var gaps: [(id: Int, a: Sample, b: Sample)] {
        let s = d.session.samples
        return zip(s, s.dropFirst()).filter { $1.t - $0.t > DabSession.gapSeconds }.enumerated().map { ($0, $1.0, $1.1) }
    }

    @ChartContentBuilder private var gapMarks: some ChartContent {
        ForEach(gaps, id: \.id) { g in
            ForEach([g.a, g.b], id: \.t) { p in
                LineMark(x: .value("t", p.t), y: .value("°", y(p.f)), series: .value("line", "gap\(g.id)"))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 2 * scale, lineCap: .round, dash: [5 * scale, 5 * scale]))
            }
        }
    }

    @ChartContentBuilder private var projectionMarks: some ChartContent {
        ForEach(Array(d.projection.enumerated()), id: \.offset) { _, p in
            LineMark(x: .value("t", p.t), y: .value("°", y(p.f)), series: .value("line", "projection"))
                .foregroundStyle(Color.white.opacity(0.55))
                .lineStyle(StrokeStyle(lineWidth: 2 * scale, lineCap: .round, dash: [5 * scale, 5 * scale]))
                .interpolationMethod(.monotone)
        }
    }

    @ChartContentBuilder private var cueMarks: some ChartContent {
        ForEach(Array(d.cues.enumerated()), id: \.offset) { _, c in
            let style = CueStyle(c.alert)
            // Two labels that hang below their dots (the reminder, then taken off) land on top of each other
            // when the cues are close together: the earlier one goes above its dot instead.
            let crowded = style.below && d.cues.contains { $0.t > c.t && $0.t - c.t < xMax * 0.16 && CueStyle($0.alert).below }
            PointMark(x: .value("t", c.t), y: .value("°", y(c.f)))
                .symbol {
                    Circle().fill(style.color)
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 2))
                        .frame(width: 13 * scale, height: 13 * scale)
                }
                .annotation(position: crowded ? .top : (style.below ? .bottom : .topTrailing), spacing: 4,
                            overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                    Text(style.label)
                        .font(.system(size: 11 * scale, weight: .bold))
                        .padding(.horizontal, 6 * scale).padding(.vertical, 2 * scale)
                        .background(Capsule().fill(style.color.opacity(0.25)))
                        .background(Capsule().fill(Color.black.opacity(0.55)))  // so the line behind doesn't show through
                        .foregroundStyle(style.color)
                }
        }
    }

    @ChartContentBuilder private var nowMarks: some ChartContent {
        if let t = d.nowT, let f = d.nowF {
            RuleMark(x: .value("t", t))
                .foregroundStyle(Color.white.opacity(0.18))
                .lineStyle(StrokeStyle(lineWidth: 1))
            PointMark(x: .value("t", t), y: .value("°", y(f)))
                .symbol {
                    Circle().fill(color(f))
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                        .frame(width: (hover.nearNow ? 17 : 14) * scale, height: (hover.nearNow ? 17 : 14) * scale)
                        .shadow(color: color(f), radius: hover.nearNow ? 16 : 8)
                        .shadow(color: color(f).opacity(hover.nearNow ? 0.9 : 0), radius: 6)
                }
        } else if let t = d.nowT, let f = d.lostF {
            // Out of view: an open marker riding the expected curve.
            RuleMark(x: .value("t", t))
                .foregroundStyle(Color.white.opacity(0.18))
                .lineStyle(StrokeStyle(lineWidth: 1))
            PointMark(x: .value("t", t), y: .value("°", y(f)))
                .symbol {
                    Text("?")
                        .font(.system(size: 11 * scale, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .frame(width: 17 * scale, height: 17 * scale)
                        .background(Circle().fill(Color(white: 0.16)))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])))
                }
        }
    }

    @ChartContentBuilder private var hoverMarks: some ChartContent {
        if let t = hover.t, t <= xMax {
            RuleMark(x: .value("t", t))
                .foregroundStyle(Color.white.opacity(0.45))
                .lineStyle(StrokeStyle(lineWidth: 1))
            ForEach(Array(hoverValues(t).enumerated()), id: \.offset) { _, v in
                PointMark(x: .value("t", t), y: .value("°", y(v.f)))
                    .symbolSize(40 * scale * scale)
                    .foregroundStyle(v.color)
            }
        }
    }

    // MARK: Hover

    /// How a line is drawn, so the hover card can show a matching swatch (it doubles as the legend).
    private enum Stroke { case live, dotted, ghost }

    private func hoverValues(_ t: Double) -> [(label: String, f: Double, color: Color, stroke: Stroke)] {
        var out: [(String, Double, Color, Stroke)] = []
        if let f = DetailModel.value(at: t, in: d.session.samples) {
            out.append((zoneName(f), f, color(f), .live))  // named for what its colour means
        } else if let f = DetailModel.value(at: t, in: d.projection, maxGap: .infinity) {
            out.append(("Projected", f, Color.white.opacity(0.75), .dotted))
        }
        if let g = d.ghost, let f = DetailModel.value(at: t, in: g.samples, maxGap: .infinity) {
            // The grey line is the latest smooth cooldown besides this one: the dab before it, unless this is an older dab.
            out.append((g.start < d.session.start ? "Previous dab" : "Latest dab", f, Color.white.opacity(0.5), .ghost))
        }
        return out
    }

    /// A short piece of the line itself: thick and coloured, dotted, or thin and grey.
    @ViewBuilder private func swatch(_ stroke: Stroke, _ color: Color) -> some View {
        let w = 22 * scale
        switch stroke {
        case .live:
            Capsule().fill(color).frame(width: w, height: 3.2 * scale)
        case .dotted:
            Path { p in p.move(to: CGPoint(x: 1, y: scale)); p.addLine(to: CGPoint(x: w - 1, y: scale)) }
                .stroke(color, style: StrokeStyle(lineWidth: 2 * scale, lineCap: .round, dash: [3.5 * scale, 4 * scale]))
                .frame(width: w, height: 2 * scale)
        case .ghost:
            Capsule().fill(color).frame(width: w, height: 2 * scale)
        }
    }

    private func hoverCard(_ t: Double) -> some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            Text(clock(t)).font(.system(size: 12 * scale, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
            ForEach(Array(hoverValues(t).enumerated()), id: \.offset) { _, v in
                HStack(spacing: 8 * scale) {
                    swatch(v.stroke, v.color)
                    if !v.label.isEmpty { Text(v.label).foregroundStyle(.secondary) }
                    Spacer(minLength: 12 * scale)
                    Text("\(Int(y(v.f).rounded()))°\(celsius ? "C" : "F")").fontWeight(.semibold).monospacedDigit()
                }
            }
        }
        .font(.system(size: 12.5 * scale))
        .padding(10 * scale)
        .frame(minWidth: 190 * scale, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9 * scale).fill(Color(white: 0.13).opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 9 * scale).strokeBorder(Color.white.opacity(0.12)))
    }
}

/// Minutes and seconds, always as m:ss (the chart's time axis).
func clock(_ s: Double) -> String {
    let n = Int(s.rounded())
    return String(format: "%d:%02d", n / 60, n % 60)
}

struct CueStyle {
    let label: String
    let color: Color
    let below: Bool

    init(_ raw: String) {
        switch AlertEngine.Alert(rawValue: raw) {
        case .ready: (label, color, below) = ("Dab", AppModel.Zone.ready.color, false)
        case .dunk: (label, color, below) = ("Dunk", AppModel.Zone.dunk.color, false)
        case .reminder: (label, color, below) = ("Reminder", AppModel.Zone.dunk.color, true)
        case .takenOff: (label, color, below) = ("Removed", Color(red: 0.55, green: 0.95, blue: 0.6), true)
        case .cooledToLow: (label, color, below) = ("LOW", Color.orange, true)
        case .movedAway: (label, color, below) = ("?", Color(white: 0.8), false)
        case .backInView: (label, color, below) = ("Back", Color(white: 0.8), false)
        case nil: (label, color, below) = (raw, Color.gray, false)
        }
    }
}

// MARK: Sidebar

struct DetailSidebar: View {
    @EnvironmentObject var model: AppModel
    let d: DetailModel
    let scale: CGFloat
    let now: Date

    private var s: CGFloat { scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 18 * s) {
            if d.isLive { current } else { summary }
            // The temps you set and when each was reached (each with its cue), apart from what you did to end the dab.
            section("Targets") { cueRows }
            if d.ending != nil || (!d.isLive && !d.session.samples.isEmpty) {
                section("How it ended") { endingRow }
            }
            Spacer(minLength: 0)
            footnote
        }
    }

    // MARK: Top block

    private var current: some View {
        let f = d.nowF
        let zone = model.zone(forF: f)
        return VStack(alignment: .leading, spacing: 6 * s) {
            HStack(alignment: .firstTextBaseline, spacing: 3 * s) {
                Text((f ?? d.lostF).map { "\(f == nil ? "~" : "")\(Int(display($0).rounded()))°" } ?? (model.device.isConnected ? "LOW" : "—"))
                    .font(.system(size: 76 * s, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(f == nil ? Color.secondary : zone.color)
                    .contentTransition(.numericText())
                    .animation(WidgetView.still ? nil : .easeOut(duration: 0.25), value: f.map { Int($0) })
                if f != nil {
                    Text(model.prefs.showCelsius ? "C" : "F").font(.system(size: 26 * s, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10 * s) {
                if let end = d.ending {
                    // How it ended: taken off for the dunk, or left in front of the GO until LOW.
                    let dunked = end.alert == AlertEngine.Alert.takenOff.rawValue
                    let c = CueStyle(end.alert).color
                    Text(dunked ? "DUNKED" : "MISSED DUNK")
                        .textCase(nil)
                        .font(.system(size: 12 * s, weight: .bold))
                        .padding(.horizontal, 7 * s).padding(.vertical, 3 * s)
                        .background(Capsule().fill(c.opacity(0.22)))
                        .foregroundStyle(c)
                } else if f != nil, !zone.label.isEmpty {
                    Text(model.flashLabel ?? zone.label.uppercased())
                        .textCase(nil)  // the pill stays in capitals
                        .font(.system(size: 12 * s, weight: .bold))
                        .padding(.horizontal, 7 * s).padding(.vertical, 3 * s)
                        .background(Capsule().fill(zone.color.opacity(0.22)))
                        .foregroundStyle(zone.color)
                }
                if f == nil, d.lostF != nil {
                    // A quiet warning: the reading itself stays grey, the pill is the amber of the LOW line.
                    Label("OUT OF VIEW", systemImage: "eye.slash.fill")
                        .labelStyle(.titleAndIcon)
                        .textCase(nil)  // the pill stays in capitals
                        .font(.system(size: 12 * s, weight: .bold))
                        .padding(.horizontal, 7 * s).padding(.vertical, 3 * s)
                        .background(Capsule().fill(Color.orange.opacity(0.22)))
                        .foregroundStyle(Color.orange)
                    Text("estimating").font(.system(size: 14 * s)).foregroundStyle(.secondary)
                }
                if let r = d.rate, f != nil, d.ending == nil {
                    Text(rateText(r)).font(.system(size: 14 * s)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4 * s) {
            Text("Peak").font(.system(size: 13 * s)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3 * s) {
                Text(d.peak.map { "\(Int(display($0.f).rounded()))°" } ?? "—")
                    .font(.system(size: 64 * s, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(d.peak.map { model.zone(forF: $0.f).color } ?? .secondary)
                Text(model.prefs.showCelsius ? "C" : "F").font(.system(size: 22 * s, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
            }
            Text("\(clock(d.session.end.timeIntervalSince(d.session.start))) of readings")
                .font(.system(size: 13 * s)).foregroundStyle(.secondary)
        }
    }

    // MARK: Cues

    @ViewBuilder private var cueRows: some View {
        cueRow(.ready, target: d.dabF, title: "Dab")
        cueRow(.dunk, target: d.dunkF, title: "Dunk")
        if let r = d.reminderF, d.cue(.reminder) != nil || (d.isLive && d.cue(.dunk) != nil && d.ending == nil) {
            cueRow(.reminder, target: r, title: "Reminder")
        }
    }

    /// What Cooldown saw you do: take the quartz off, or leave it in front of the GO until LOW.
    @ViewBuilder private var endingRow: some View {
        if let end = d.ending {
            let style = CueStyle(end.alert)
            row(color: style.color, done: true,
                title: end.alert == AlertEngine.Alert.takenOff.rawValue ? "Quartz removed at \(model.prefs.format(f: end.f))" : "Left to cool to LOW",
                value: when(end.t))
        } else if !d.isLive, let last = d.session.samples.last {
            row(color: .gray, done: false, title: "Readings stopped at \(model.prefs.format(f: last.f))", value: clock(last.t))
        }
    }

    private func cueRow(_ a: AlertEngine.Alert, target: Double, title: String) -> some View {
        let style = CueStyle(a.rawValue)
        let label = "\(title) \(model.prefs.format(f: target))"
        if let c = d.cue(a) {
            return row(color: style.color, done: true, title: label, value: when(c.t))
        }
        if d.isLive, d.ending == nil {
            if let eta = d.eta(to: target) { return row(color: style.color, done: false, title: label, value: eta < 1 ? "any second" : "in \(clock(eta))") }
            if let f = d.nowF, a == .ready, abs(f - target) <= 20 { return row(color: style.color, done: false, title: label, value: "now") }
            return row(color: style.color, done: false, title: label, value: "—")
        }
        // A saved dab with no cue here: either it never got that cool, or the cue wasn't armed.
        let reached = d.session.samples.contains { $0.f <= target } && (d.peak?.f ?? 0) > target
        return row(color: style.color.opacity(0.5), done: false, title: label, value: reached ? "no cue" : "not reached")
    }

    /// "0:42 ago" while live, otherwise the time into the session.
    private func when(_ t: Double) -> String {
        if d.isLive { return "\(clock(max(0, now.timeIntervalSince(d.session.start) - t))) ago" }
        return "at \(clock(t))"
    }

    private var footnote: some View {
        var lines: [String] = []
        if d.isLive, !d.projection.isEmpty {
            if let r = model.referenceSession {
                lines.append("The countdown follows your cooldown from \(r.start.formatted(.dateTime.month(.abbreviated).day().hour().minute())).")
            } else {
                lines.append("The countdown uses the cooling rate so far.")
            }
        }
        return Text(lines.joined(separator: " "))
            .textCase(nil)  // a sentence, with its capitals
            .font(.system(size: 11 * s))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Building blocks

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9 * s) {
            Text(title.uppercased())
                .font(.system(size: 11 * s, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.tertiary)
            content()
        }
    }

    private func row(color: Color, done: Bool, title: String, value: String) -> some View {
        HStack(spacing: 9 * s) {
            ZStack {
                Circle().fill(done ? color : Color.clear)
                Circle().strokeBorder(color, lineWidth: 1.6 * s)
                if done { Image(systemName: "checkmark").font(.system(size: 7 * s, weight: .heavy)).foregroundStyle(.black.opacity(0.75)) }
            }
            .frame(width: 13 * s, height: 13 * s)
            Text(title).foregroundStyle(done ? .primary : .secondary)
            Spacer(minLength: 8 * s)
            Text(value).monospacedDigit().foregroundStyle(done ? .secondary : .primary).fontWeight(done ? .regular : .semibold)
        }
        .font(.system(size: 15 * s))
    }

    private func display(_ f: Double) -> Double { model.prefs.showCelsius ? Temp.c(fromF: f) : f }

    private func rateText(_ r: Double) -> String {
        let v = model.prefs.showCelsius ? r * 5 / 9 : r
        let unit = model.prefs.showCelsius ? "°C/s" : "°F/s"
        if abs(v) < 0.15 { return "holding steady" }
        return String(format: v < 0 ? "↓ %.1f%@" : "↑ %.1f%@", abs(v), unit)  // the pill already says what it's doing
    }
}

/// Cooldown's mark: a cooling curve coming to rest, hot at the top to cool at the bottom in the zone colours.
struct CooldownMark: View {
    private struct Curve: Shape {
        func path(in r: CGRect) -> Path {
            let s = min(r.width, r.height)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * s, y: r.minY + y * s) }
            var line = Path()
            line.move(to: p(0.15, 0.12))
            line.addCurve(to: p(0.85, 0.80), control1: p(0.20, 0.66), control2: p(0.48, 0.79))
            return line
        }
    }

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            LinearGradient(stops: [.init(color: AppModel.Zone.hot.color, location: 0.15),
                                   .init(color: AppModel.Zone.ready.color, location: 0.5),
                                   .init(color: AppModel.Zone.cooling.color, location: 0.85)],
                           startPoint: .top, endPoint: .bottom)
                .mask {
                    ZStack {
                        Curve().stroke(style: StrokeStyle(lineWidth: 0.14 * s, lineCap: .round))
                        Circle().frame(width: 0.24 * s, height: 0.24 * s).position(x: 0.85 * s, y: 0.80 * s)
                    }
                }
        }
    }
}
