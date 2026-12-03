import SwiftUI

/// Popover shown from the menu-bar item.
struct MenuView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let t = model.engine.tempF
        let zone = model.zone(forF: t)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(t.map { model.prefs.format(f: $0, unit: true) }
                     ?? model.engine.lostSight.map { "~" + model.prefs.format(f: $0.estimate(at: Date()), unit: true) }
                     ?? (model.device.isConnected ? "LOW" : "—"))
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(t == nil ? Color.secondary : zone.color)
                Spacer()
                if t != nil {
                    Text(zone.label).font(.headline).foregroundStyle(zone.color)
                }
            }
            if let eta = model.engine.eta, eta >= 1, let target = model.engine.etaTargetF {
                Text("\(target == Double(model.prefs.dabTargetF) ? "Dab temp" : (target == Double(model.prefs.dunkTargetF) ? "Dunk temp" : "Dunk reminder")) in about \(formatETA(eta))")
                    .foregroundStyle(.secondary)
            }
            Label(model.statusLine, systemImage: model.device.isConnected ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                .font(.callout)
                .foregroundStyle(.secondary)

            Divider()

            TargetRow(title: "Dab", value: $model.prefs.dabTargetF, range: 300...900, color: AppModel.Zone.ready.color)
            TargetRow(title: "Dunk", value: $model.prefs.dunkTargetF, range: 150...500, color: AppModel.Zone.dunk.color)

            Divider()

            // Every cue's sound, named as in Settings → Alerts (which also picks the sounds), grouped by what
            // they're for.
            Text("Chimes").font(.callout).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                chimeGroup("Temperatures")
                GridRow {
                    Toggle("Ready to dab", isOn: $model.prefs.readyAlert)
                    Toggle("Time to dunk", isOn: $model.prefs.dunkAlert)
                }
                GridRow {
                    Toggle("Dunk reminder", isOn: $model.prefs.reminderAlert)
                }
                chimeGroup("After the dunk").padding(.top, 5)
                GridRow {
                    Toggle("Taken off in time", isOn: $model.prefs.takenOffAlert)
                    Toggle("Left too long", isOn: $model.prefs.lowAlert)
                }
                chimeGroup("Thermometer aim").padding(.top, 5)
                GridRow {
                    Toggle("Moved out of view", isOn: $model.prefs.movedAwayAlert)
                    Toggle("Back in view", isOn: $model.prefs.backInViewAlert)
                }
            }

            Divider()

            Toggle("Show desktop widget", isOn: $model.prefs.widgetVisible)

            Button {
                AppDelegate.shared?.detail.show()
            } label: {
                Label("Detail View", systemImage: "chart.xyaxis.line")
            }

            HStack {
                Button("Test Chimes") {
                    model.test(.ready)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { model.test(.dunk) }
                }
                Spacer()
                Button("Settings…") { AppDelegate.shared?.showSettings() }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .toggleStyle(.checkbox)
        .padding(16)
        .frame(width: 300)
    }
}

extension MenuView {
    /// A small heading over one group of chime toggles.
    fileprivate func chimeGroup(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .kerning(0.4)
            .foregroundStyle(.tertiary)
            .gridCellColumns(2)
    }
}

struct TargetRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let color: Color
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("\(title) temp")
            Spacer()
            Text(model.prefs.format(f: Double(value), unit: true))
                .monospacedDigit()
                .frame(minWidth: 56, alignment: .trailing)
            Stepper("", value: $value, in: range, step: 5).labelsHidden()
        }
    }
}
