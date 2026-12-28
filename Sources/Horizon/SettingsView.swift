import HorizonAmbient
import HorizonCore
import HorizonSystem
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    var body: some View {
        TabView {
            Tab("Picture", systemImage: "display") { PictureSettings(model: model) }
            Tab("Controls", systemImage: "keyboard") { ControlSettings(model: model) }
            Tab("Around you", systemImage: "bell") { AmbientSettings(model: model) }
            Tab("Your Mac", systemImage: "macwindow") { MacSettings() }
        }.frame(width: 560, height: 520)
    }
}

private struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).padding(.leading, 10).frame(maxWidth: .infinity, alignment: .leading) }
}

private struct PictureSettings: View {
    @Bindable var model: AppModel
    @State private var displays: [DisplayFacts] = []
    var body: some View {
        Form {
            Section {
                Picker("Head tracking", selection: $model.mode) {
                    Text("Monitors around you").tag(TrackingMode.around)
                    Text("Held by the glasses").tag(TrackingMode.steady)
                }
                Text(model.mode == .around
                    ? "Horizon keeps every monitor in place as you turn. Set the glasses to Follow, with the stabilizer off, so only one of them moves the picture."
                    : "The glasses' own chip holds the picture still. Set the glasses to Anchor: one full-size monitor, or two side by side with Ultrawide on. Switch monitors with a shortcut or by moving the pointer onto one.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Text enhancement", isOn: $model.enhancesText)
                Toggle("Extra-sharp text", isOn: $model.sharp).disabled(model.session.isActive)
                Toggle("Move the pointer when focusing a monitor", isOn: $model.movesPointer)
            } footer: { Footnote("Text enhancement keeps letters crisp while your head moves. Extra-sharp draws each monitor at twice its resolution. It takes effect at the next start.") }
            Section {
                LabeledContent("Look-ahead") {
                    HStack { Slider(value: $model.displayLead, in: 0...48, step: 3).frame(width: 200); Text("\(Int(model.displayLead)) ms").monospacedDigit().frame(width: 48, alignment: .trailing) }
                }
            } footer: { Footnote("Covers the time the picture takes to reach your eyes. More if monitors trail behind your head when you turn, less if they run ahead.") }
            if model.session.glasses == nil {
                Section("Glasses not found?") {
                    ForEach(displays.filter { !$0.isBuiltIn && !$0.isHorizon }, id: \.id) { d in
                        LabeledContent("\(d.name), \(d.pixelsWide) × \(d.pixelsHigh)") {
                            Button("These are my glasses") {
                                model.chooseGlasses(d.name)
                            }
                        }
                    }
                    if displays.allSatisfy(\.isBuiltIn) { Text("No other display is connected.").foregroundStyle(.secondary) }
                }
            }
            if let name = model.session.chosenGlasses {
                Section { LabeledContent("Using “\(name)” as the glasses") { Button("Forget") { model.chooseGlasses(nil) } } }
            }
            if let f = model.glassesState.firmware { Section { LabeledContent("Glasses firmware", value: f) } }
        }.formStyle(.grouped).onAppear { displays = Displays.facts() }
    }
}

private struct ControlSettings: View {
    @Bindable var model: AppModel
    @State private var windowsAllowed = Windows.isAllowed
    private let shortcuts = [
        ("1 to 4", "Focus a monitor, again to leave"), ("F", "Focus the monitor you look at"), ("Tab", "Next monitor"),
        ("R", "Recenter"), ("Shift R", "Recenter, level with the horizon"), ("S", "Held by the glasses, on or off"),
        ("E", "Text enhancement, on or off"), ("− and =", "Less or more look-ahead"), ("P", "Bring the pointer to where you look"), ("G", "Glance: time, agents, music"), ("Escape", "Stop Horizon"),
    ]
    var body: some View {
        Form {
            Section {
                ForEach(shortcuts, id: \.0) { LabeledContent($0.1, value: "⌃⌥ \($0.0)") }
            } header: { Text("Shortcuts, while Horizon is on") } footer: {
                if model.refusedShortcuts > 0 { Footnote("\(model.refusedShortcuts) of these are used by another app and will not work here.") }
            }
            Section {
                LabeledContent("Send the front window to a monitor", value: "⌃⌥⇧ 1 to 4")
                LabeledContent("Bring it back to this Mac", value: "⌃⌥⇧ 0")
                if !windowsAllowed { Button("Allow Horizon to move windows…") { Windows.request() } }
            } header: { Text("Windows") } footer: {
                Footnote(windowsAllowed ? "Horizon also puts windows back on their monitors when you start again." : "Needs Accessibility. Dragging windows between monitors works without it.")
            }
            Section {
                Toggle("Use the buttons on the glasses", isOn: $model.usesButtons)
                if model.usesButtons {
                    ForEach(AppModel.pressKinds, id: \.id) { k in
                        Picker(k.title, selection: Binding(get: { model.buttonActions[k.id] ?? .none }, set: { model.setButton(k.id, $0) })) {
                            ForEach(HorizonAction.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }
                if let p = model.glassesState.buttonsProblem { Text(p).foregroundStyle(.secondary) }
            } header: { Text("Glasses buttons") } footer: {
                Footnote("While this is on, the buttons no longer change brightness or mode. They return to normal when Horizon stops, even if it crashes. Not yet confirmed on the XREAL 1S.")
            }
        }.formStyle(.grouped)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in windowsAllowed = Windows.isAllowed }
    }
}

private struct AmbientSettings: View {
    @Bindable var model: AppModel
    @State private var address = ""
    @State private var adding = false
    var body: some View {
        Form {
            Section {
                ForEach(model.companion.machines, id: \.endpoint) { m in
                    LabeledContent(m.endpoint.host ?? "Machine") {
                        Button("Remove") { Task {
                            if await model.companion.remove(m) { model.defaults.set(!model.companion.machines.isEmpty, forKey: "hasMachines") }
                        } }
                    }
                    if let t = model.companion.trouble(with: m) { Text(t).font(.callout).foregroundStyle(.secondary) }
                }
                HStack {
                    TextField("Address", text: $address, prompt: Text("https://…"))
                    Button("Add…") {
                        guard let window = NSApp.keyWindow else { return }
                        adding = true
                        Task {
                            if await model.companion.addMachine(address, window: window) { address = ""; model.defaults.set(true, forKey: "hasMachines") }
                            adding = false
                        }
                    }.disabled(address.isEmpty || adding)
                }
                if model.companion.signInNeeded { Text("A machine needs you to sign in again. Remove it and add it once more.").foregroundStyle(.secondary) }
            } header: { Text("T3 Code agents") } footer: {
                Footnote("Copy the MCP URL from T3 Code, Settings, Sharing & access, and choose Read only. A short note appears in the glasses when an agent needs you, fails or finishes.")
            }
            Section {
                Toggle("Quiet", isOn: Binding(get: { model.companion.isQuiet }, set: { model.companion.setQuiet($0) }))
                Toggle("Know what Music and Spotify are playing", isOn: $model.showsMusic)
            } header: { Text("Notes") } footer: { Footnote("Quiet holds every note back and gives you one summary afterwards.") }
            Section {
                Toggle("Nod twice to open T3 Code, shake twice to dismiss", isOn: $model.usesGestures)
                if model.usesGestures { Toggle("Use AirPods when the glasses give no motion", isOn: $model.usesAirPods) }
                Toggle("Voice commands", isOn: Binding(get: { model.usesVoice }, set: { on in Task { await model.setVoice(on) } }))
            } header: { Text("Hands-free") } footer: {
                Footnote("Head gestures only count for a few seconds after an agent asks for you. For voice, press ⌃⌥ V and speak; recognition stays on this Mac. A new shortcut works from the next start.")
            }
            if let p = model.companion.problem { Text(p).foregroundStyle(.secondary) }
        }.formStyle(.grouped)
    }
}

/// Suggestions only. Horizon opens the right pane and changes nothing itself.
private struct MacSettings: View {
    private let tips: [(String, String, String)] = [
        ("Keep the Dock and menu bar out of the way", "Turn on automatic hiding for both. Each monitor gains about a tenth of its height.", "com.apple.Desktop-Settings.extension"),
        ("Give each monitor its own Spaces", "Turn on “Displays have separate Spaces” in Mission Control, so a full-screen app on one leaves the others alone.", "com.apple.Desktop-Settings.extension"),
        ("Find the pointer", "Turn on “Shake mouse pointer to locate”, or make it larger, under Accessibility, Display, Pointer.", "com.apple.Accessibility-Settings.extension"),
    ]
    var body: some View {
        Form {
            Section {
                ForEach(tips, id: \.0) { t in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.0).fontWeight(.medium)
                        Text(t.1).font(.callout).foregroundStyle(.secondary)
                        Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:\(t.2)")!) }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Firefox").fontWeight(.medium)
                    Text("Hide the sidebar and use one window per monitor. If pages look small, set Default zoom to 110% in Firefox’s settings.").font(.callout).foregroundStyle(.secondary)
                }
            } footer: { Footnote("These are suggestions. Horizon never changes them for you.") }
        }.formStyle(.grouped)
    }
}
