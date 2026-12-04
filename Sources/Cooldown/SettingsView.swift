import AppKit
import Charts
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView(selection: $model.ui.settingsTab) {
            AlertsTab().tabItem { Label("Alerts", systemImage: "bell") }.tag("alerts")
            WidgetTab().tabItem { Label("Widget", systemImage: "rectangle.on.rectangle") }.tag("widget")
            DeviceTab().tabItem { Label("Device", systemImage: "thermometer.medium") }.tag("device")
            HistoryTab().tabItem { Label("History", systemImage: "chart.xyaxis.line") }.tag("history")
        }
        .frame(width: 560, height: 760)
    }
}

// MARK: Alerts

struct AlertsTab: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var outputs = AudioOutputs.shared

    private func getMemePack() {
        model.ui.memePackStatus = "Downloading…"
        MemePack.download { failed in
            if failed.count == MemePack.clips.count {
                model.ui.memePackStatus = "Couldn't download the clips. Check the connection and try again."
                return
            }
            MemePack.apply(to: model.prefs)
            model.ui.memePackStatus = failed.isEmpty ? "Done: the meme pack is now your alert sound set."
                                                     : "Done, except: " + failed.joined(separator: ", ")
            Chime.shared.preview(model.prefs.readySound, prefs: model.prefs)
        }
    }

    private func addSoundFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a sound for Cooldown's alerts"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let id = try SoundCatalog.add(url)
            model.objectWillChange.send()
            Chime.shared.preview(id, prefs: model.prefs)
        } catch {
            Log.write("adding sound failed: \(error)")
        }
    }

    var body: some View {
        Form {
            Section("Targets") {
                TargetRow(title: "Dab", value: $model.prefs.dabTargetF, range: 300...900, color: AppModel.Zone.ready.color)
                TargetRow(title: "Dunk", value: $model.prefs.dunkTargetF, range: 150...500, color: AppModel.Zone.dunk.color)
                TargetRow(title: "Dunk reminder", value: $model.prefs.reminderTargetF, range: 205...495, color: AppModel.Zone.dunk.color.opacity(0.55))
                Toggle("Keep the GO's AP and Dunk presets matched to these", isOn: $model.prefs.syncTargetsToDevice)
                Text("The GO's own lights and beeps follow its active preset and its Dunk preset. With this on, changing a target here updates the GO too, and AP is selected whenever it connects (its right button only cycles Low / Medium / High).")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Silence the GO's beeps while this Mac is announcing a dab", isOn: $model.prefs.quietGoDuringDab)
                Text("So the GO and the Mac don't play over each other. They're switched back on as soon as the dab is over (quartz taken off, cooled to LOW, or no readings for 90 s) and when Cooldown quits, so the GO beeps normally on its own. Skipped if the Mac's alerts are off, its sound is muted, or the headset the alerts play on is switched off (Arctis Nova Elite).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Sounds on this Mac") {
                SoundRow(title: "Ready to dab", detail: "cooled down to the dab temp",
                         enabled: $model.prefs.readyAlert, sound: $model.prefs.readySound)
                SoundRow(title: "Time to dunk", detail: "cooled down to the dunk temp",
                         enabled: $model.prefs.dunkAlert, sound: $model.prefs.dunkSound)
                SoundRow(title: "Dunk reminder", detail: model.prefs.reminderTargetF < model.prefs.dunkTargetF
                            ? "still in front of the GO at \(model.prefs.format(f: Double(model.prefs.reminderTargetF)))"
                            : "set the reminder temp below the dunk temp",
                         enabled: $model.prefs.reminderAlert, sound: $model.prefs.reminderSound)
                SoundRow(title: "Quartz removed", detail: "moved away after the dunk alert, before LOW",
                         enabled: $model.prefs.takenOffAlert, sound: $model.prefs.takenOffSound)
                SoundRow(title: "Left too long", detail: "cooled all the way to LOW (about 203°F) in front of the GO",
                         enabled: $model.prefs.lowAlert, sound: $model.prefs.lowSound)
                SoundRow(title: "Moved out of view", detail: "aimed away mid-cooldown; the other alerts wait until it's back",
                         enabled: $model.prefs.movedAwayAlert, sound: $model.prefs.movedAwaySound)
                SoundRow(title: "Back in view", detail: "the GO can see the quartz again after it moved out of view",
                         enabled: $model.prefs.backInViewAlert, sound: $model.prefs.backInViewSound)
                HStack {
                    Text("Volume")
                    Slider(value: $model.prefs.volume, in: 0.1...1)
                }
                Picker("Play dab, dunk and reminder alerts", selection: $model.prefs.repeats) {
                    Text("Once").tag(1); Text("Twice").tag(2); Text("Three times").tag(3)
                }
                Toggle("Also say \"Ready to dab\" / \"Dunk it\"", isOn: $model.prefs.speak)
                HStack {
                    Button("Test Ready") { model.test(.ready) }
                    Button("Test Dunk") { model.test(.dunk) }
                    Spacer()
                    Button("Add a Sound File…") { addSoundFile() }
                }
                Text("Picking a sound plays it. Your own files (any audio file) appear under \"Your sounds\" in every list.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(MemePack.isInstalled ? "Use the Meme Pack" : "Get the Meme Pack") { getMemePack() }
                        .disabled(model.ui.memePackStatus == "Downloading…")
                    if let status = model.ui.memePackStatus {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Optional: downloads nine short meme clips (vine boom, bruh, great job…) from myinstants.com onto this Mac and makes them the alert sounds. They belong to their creators and aren't part of Cooldown.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Play alerts on") {
                OutputRow(id: AudioOutputs.system, title: "The Mac's current output",
                          detail: outputs.name(of: outputs.defaultUID) + " (changes with the Sound menu)", previewUID: outputs.defaultUID)
                ForEach(outputs.all) { o in
                    OutputRow(id: o.id, title: o.name, detail: nil, previewUID: o.id)
                }
                Text("Tick more than one to hear alerts whether or not you're wearing headphones, e.g. the headset and the speakers. ▶ plays the ready sound on just that output.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("General") {
                Toggle("Show temperatures in °C", isOn: $model.prefs.showCelsius)
                Toggle("Open Cooldown at login", isOn: Binding(get: { model.prefs.launchAtLogin },
                                                                  set: { model.prefs.launchAtLogin = $0 }))
            }
        }
        .formStyle(.grouped)
    }
}

/// One alert: on/off, which sound, and a play button. Choosing a sound plays it.
struct SoundRow: View {
    @EnvironmentObject var model: AppModel
    let title: String
    let detail: String
    @Binding var enabled: Bool
    @Binding var sound: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: Binding(get: { sound }, set: { new in
                sound = new
                Chime.shared.preview(new, prefs: model.prefs)
            })) {
                ForEach(SoundCatalog.groups()) { group in
                    Section(group.title) {
                        ForEach(group.options) { Text($0.name).tag($0.id) }
                    }
                }
            }
            .labelsHidden()
            .frame(width: 170)
            .disabled(!enabled)
            Button { Chime.shared.preview(sound, prefs: model.prefs) } label: { Image(systemName: "play.fill") }
                .buttonStyle(.borderless)
                .help("Play this sound")
            Toggle(title, isOn: $enabled).labelsHidden().padding(.leading, 6)
        }
    }
}

/// One audio output: whether alerts play there, plus a button to try it alone.
struct OutputRow: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let title: String
    let detail: String?
    let previewUID: String?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button { Chime.shared.preview(output: previewUID, prefs: model.prefs) } label: { Image(systemName: "play.fill") }
                .buttonStyle(.borderless)
                .help("Play the ready sound on this output only")
            Toggle(title, isOn: Binding(get: { model.prefs.alertOutputs.contains(id) }, set: { on in
                var list = model.prefs.alertOutputs.filter { $0 != id }
                if on { list.append(id) }
                if !list.isEmpty { model.prefs.alertOutputs = list }  // always keep at least one
            }))
            .labelsHidden()
            .padding(.leading, 6)
        }
    }
}

// MARK: Widget

struct WidgetTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Toggle("Show the desktop widget", isOn: $model.prefs.widgetVisible)
            Picker("Position", selection: $model.prefs.widgetFloats) {
                Text("Float above all windows").tag(true)
                Text("On the desktop, behind windows").tag(false)
            }
            .pickerStyle(.radioGroup)
            Toggle("Large", isOn: $model.prefs.widgetLarge)
            Toggle("Lock position", isOn: $model.prefs.widgetLocked)
            Button("Move Widget Back to the Top Right") { AppDelegate.shared?.widget?.resetPosition() }
                .disabled(model.prefs.widgetLocked)
            Text(model.prefs.widgetLocked ? "Locked: unlock to drag it somewhere else. Right-click it for options."
                                          : "Drag the widget anywhere. Right-click it for options.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

// MARK: Device

struct DeviceTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Connection") {
                LabeledContent("Status", value: model.statusLine)
                if let m = model.device.model {
                    LabeledContent("Model", value: [m, model.device.firmware].compactMap { $0 }.joined(separator: " · "))
                }
                if !model.device.isConnected {
                    Text("The GO only advertises while in pairing mode: click its left button 5 times (blue blink, double beep). Close the IR Sync app on your phone first — the GO talks to one device at a time.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Re-read Settings") { model.device.refreshSettings { s in model.ui.draft = s } }
                        .disabled(!model.device.isConnected)
                    Button("Forget This GO") { model.device.forgetDevice() }
                }
            }
            if var d = model.ui.draft ?? model.device.settings {
                Section("Settings on the GO") {
                    Picker("Active preset", selection: Binding(get: { d.activePreset }, set: { d.activePreset = $0; model.ui.draft = d })) {
                        ForEach(Preset.allCases) { Text($0.label).tag($0) }
                    }
                    tempField("Low", d.lo) { d.lo = $0; model.ui.draft = d }
                    tempField("Medium", d.md) { d.md = $0; model.ui.draft = d }
                    tempField("High", d.hi) { d.hi = $0; model.ui.draft = d }
                    tempField("App (AP)", d.ap) { d.ap = $0; model.ui.draft = d }
                    tempField("Dunk", d.dunk) { d.dunk = $0; model.ui.draft = d }
                    Toggle("Sound alerts (the GO beeps at the active preset and the dunk temp)",
                           isOn: Binding(get: { d.beep }, set: { d.beep = $0; model.ui.draft = d }))
                    if model.prefs.quietGoDuringDab {
                        Text("Cooldown turns these off during dabs it's announcing and back on after (Settings → Alerts). On the GO: hold the right button 3 s to mute or unmute.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Dunk alarm", isOn: Binding(get: { d.dunkAlarm }, set: { d.dunkAlarm = $0; model.ui.draft = d }))
                    Toggle("Light alerts", isOn: Binding(get: { d.lightAlerts }, set: { d.lightAlerts = $0; model.ui.draft = d }))
                    Picker("LED guide light", selection: Binding(get: { d.guideLight ? (d.guideLightFull ? 2 : 1) : 0 },
                                                                 set: { d.guideLight = $0 > 0; d.guideLightFull = $0 == 2; model.ui.draft = d })) {
                        Text("Off").tag(0); Text("50%").tag(1); Text("100%").tag(2)
                    }
                    .pickerStyle(.segmented)
                    Picker("Screen", selection: Binding(get: { d.screenNormalOrientation }, set: { d.screenNormalOrientation = $0; model.ui.draft = d })) {
                        Text("Normal").tag(true); Text("Upside down").tag(false)
                    }
                    .pickerStyle(.segmented)
                    Picker("Screen unit", selection: Binding(get: { d.fahrenheitFlag }, set: { f in
                        guard f != d.fahrenheitFlag else { return }
                        // The GO stores presets in its screen unit, so convert them along with it (as IR Sync does).
                        func conv(_ v: Int) -> Int { Int((f ? Temp.f(fromC: Double(v)) : Temp.c(fromF: Double(v))).rounded()) }
                        d.lo = conv(d.lo); d.md = conv(d.md); d.hi = conv(d.hi); d.ap = conv(d.ap); d.dunk = conv(d.dunk)
                        d.fahrenheitFlag = f
                        model.ui.draft = d
                    })) {
                        Text("°F").tag(true); Text("°C").tag(false)
                    }
                    .pickerStyle(.segmented)
                    Text("Same options as the GO's settings screen in the IR Sync app. If the phone app connects to the GO, it pushes its own saved copy of these settings back onto it.")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Raw bytes", value: String(format: "options 0x%02X · unit/preset 0x%02X", d.ledSwitch, d.tempClass))
                        .font(.caption)
                }
                Section {
                    HStack {
                        Button("Write to GO") {
                            model.ui.deviceMessage = "Writing…"
                            model.device.write(d) { ok in
                                model.ui.deviceMessage = ok ? "Saved on the GO." : (model.device.lastError ?? "Write failed.")
                                model.ui.draft = nil
                            }
                        }
                        .disabled(!model.device.isConnected || model.device.busy || d == model.device.settings)
                        Button("Discard Changes") { model.ui.draft = nil; model.ui.deviceMessage = nil }
                            .disabled(model.ui.draft == nil)
                    }
                    if let msg = model.ui.deviceMessage { Text(msg).font(.caption).foregroundStyle(.secondary) }
                }
            } else {
                Section { Text("Connect the GO to see and change its settings.").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }

    private func tempField(_ label: String, _ value: Int, set: @escaping (Int) -> Void) -> some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                TextField("", value: Binding(get: { value }, set: { set(max(0, min(999, $0))) }), format: .number)
                    .frame(width: 70)
                    .multilineTextAlignment(.trailing)
                Stepper("", value: Binding(get: { value }, set: { set(max(0, min(999, $0))) }), step: 5).labelsHidden()
            }
        }
    }
}

// MARK: History

struct HistoryTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HSplitView {
            List(model.history.sessions, selection: $model.ui.historySelection) { s in
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.start.formatted(date: .abbreviated, time: .shortened))
                    Text("peak \(model.prefs.format(f: s.peakF))" + (s.readyToDunk.map { " · dab→dunk \(formatETA($0))" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .tag(s)
                .contextMenu { Button("Delete") { model.history.delete(s); if model.ui.historySelection == s { model.ui.historySelection = nil } } }
            }
            .frame(minWidth: 190, maxWidth: 230)

            VStack(alignment: .leading) {
                if let s = model.ui.historySelection ?? model.history.sessions.first {
                    SessionChart(session: s)
                } else {
                    Spacer()
                    Text("Sessions show up here after each dab: the GO's readings from the moment the quartz reads hot until you stop aiming at it.")
                        .foregroundStyle(.secondary)
                        .padding()
                    Spacer()
                }
                HStack {
                    Spacer()
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: History.folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(History.folder)
                    }
                }
            }
            .padding()
        }
    }
}

struct SessionChart: View {
    let session: DabSession
    @EnvironmentObject var model: AppModel

    var body: some View {
        let toDisplay: (Double) -> Double = { model.prefs.showCelsius ? Temp.c(fromF: $0) : $0 }
        VStack(alignment: .leading, spacing: 8) {
            Text(session.start.formatted(date: .complete, time: .shortened)).font(.headline)
            HStack(spacing: 18) {
                stat("Peak", model.prefs.format(f: session.peakF, unit: true))
                if let r = session.readyAt { stat("Dab temp at", formatETA(r.timeIntervalSince(session.start))) }
                if let d = session.readyToDunk { stat("Dab → dunk", formatETA(d)) }
            }
            Chart {
                ForEach(session.samples, id: \.t) { p in
                    LineMark(x: .value("Seconds", p.t), y: .value("Temp", toDisplay(p.f)))
                        .interpolationMethod(.monotone)
                }
                RuleMark(y: .value("Dab", toDisplay(Double(session.dabTargetF))))
                    .foregroundStyle(AppModel.Zone.ready.color)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                RuleMark(y: .value("Dunk", toDisplay(Double(session.dunkTargetF))))
                    .foregroundStyle(AppModel.Zone.dunk.color)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            .chartXAxisLabel("seconds")
            .chartYAxisLabel(model.prefs.showCelsius ? "°C" : "°F")
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit())
        }
    }
}
