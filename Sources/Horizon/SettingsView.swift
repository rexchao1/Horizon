import HorizonAmbient
import HorizonCore
import HorizonGlasses
import HorizonGuard
import HorizonSystem
import SwiftUI

struct SettingsView: View {
    enum Pane: String, CaseIterable { case glasses, picture, shortcuts, notes, mac }
    @Bindable var model: AppModel
    @State private var pane = Pane.glasses
    var body: some View {
        TabView(selection: $pane) {
            Tab("Glasses", systemImage: "eyeglasses", value: .glasses) { Self.view(.glasses, model) }
            Tab("Picture", systemImage: "display", value: .picture) { Self.view(.picture, model) }
            Tab("Shortcuts", systemImage: "keyboard", value: .shortcuts) { Self.view(.shortcuts, model) }
            Tab("Notes", systemImage: "bell", value: .notes) { Self.view(.notes, model) }
            Tab("Your Mac", systemImage: "macwindow", value: .mac) { Self.view(.mac, model) }
        }.frame(width: 580, height: 560)
    }

    @ViewBuilder static func view(_ pane: Pane, _ model: AppModel) -> some View {
        switch pane {
        case .glasses: GlassesSettings(model: model)
        case .picture: PictureSettings(model: model)
        case .shortcuts: ControlSettings(model: model)
        case .notes: AmbientSettings(model: model)
        case .mac: MacSettings()
        }
    }
}

private struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).padding(.leading, 10).frame(maxWidth: .infinity, alignment: .leading) }
}

/// What one sets once. Brightness, tint, colour and sound are in the main window.
private struct GlassesSettings: View {
    @Bindable var model: AppModel
    @State private var displays: [DisplayFacts] = []

    var body: some View {
        let look = model.look, isOff = look.settings.isEmpty
        Form {
            Section {
                Picker("Turn off when not used", selection: number(.autoOff, look)) {
                    ForEach(Array(["After 30 seconds", "After 5 minutes", "After 10 minutes", "After 20 minutes", "After 1 hour", "Never"].enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                    if look.settings[.autoOff] == nil { Text("Not known").tag(-1) }
                }
                Toggle("Turn the screens off when you take them off", isOn: flag(.sleepsWhenTakenOff, look))
                Toggle("Steady the picture in a car or train", isOn: flag(.stabilizer, look))
            } footer: {
                Footnote(isOff ? "Horizon can change these while it is on and the glasses are plugged in." : "The glasses remember these. Steadying is for when everything shakes. At a desk it makes the monitors follow your head a little.")
            }
            .disabled(isOff)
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
            } footer: { Footnote("While this is on, the buttons no longer change brightness. They return to normal when Horizon stops.") }
            if look.glasses == nil {
                Section("Glasses not found?") {
                    let others = displays.filter { !$0.isBuiltIn && !$0.isHorizon }
                    ForEach(others, id: \.id) { d in
                        LabeledContent("\(d.name), \(d.pixelsWide) × \(d.pixelsHigh)" as String) { Button("These are my glasses") { model.chooseGlasses(d.name) } }
                    }
                    if others.isEmpty { Text("This Mac sees no other display. Check that the cable sits firmly at both ends.").foregroundStyle(.secondary) }
                }
            }
            if let name = model.session.chosenGlasses { Section { LabeledContent("Using “\(name)” as the glasses") { Button("Forget") { model.chooseGlasses(nil) } } } }
            if let f = model.glassesState.firmware { Section { LabeledContent("Software on the glasses", value: f) } }
        }
        .formStyle(.grouped)
        .onAppear { displays = Displays.facts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in displays = Displays.facts() }
    }

    private func number(_ s: ControlWire.Setting, _ look: Look) -> Binding<Int> { Binding(get: { look.settings[s] ?? -1 }, set: { if $0 >= 0 { model.panel.set(s, to: $0) } }) }
    private func flag(_ s: ControlWire.Setting, _ look: Look) -> Binding<Bool> { Binding(get: { look.settings[s] == 1 }, set: { model.panel.set(s, to: $0 ? 1 : 0) }) }
}

private struct PictureSettings: View {
    @Bindable var model: AppModel
    var body: some View {
        Form {
            Section {
                Toggle("Keep text crisp while your head moves", isOn: $model.enhancesText)
                Toggle("Extra sharp text", isOn: $model.sharp).disabled(model.session.isActive)
            } footer: { Footnote("Extra sharp costs the Mac a little more work. A change counts from the next start.") }
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Look-ahead", value: AppModel.leadInWords(model.displayLead).capitalized(with: nil))
                    HStack(spacing: 10) {
                        Text("Less").font(.callout).foregroundStyle(.secondary)
                        Slider(value: $model.displayLead, in: 0...48, step: 3) { Text("Look-ahead") }.labelsHidden()
                        Text("More").font(.callout).foregroundStyle(.secondary)
                        Button("Standard") { model.displayLead = AppModel.standardLead }.disabled(model.displayLead == AppModel.standardLead)
                    }
                }
            } footer: { Footnote("Turn your head from side to side. If the monitors trail behind, choose more. If they run ahead, choose less.") }
            Section {
                Picker("Keep edges upright while turning", selection: $model.rowCorrection) {
                    Text("Standard").tag(1)
                    Text("Reversed").tag(-1)
                    Text("Off").tag(0)
                }
            } footer: { Footnote("If the sides of a monitor lean while you turn your head, try another choice.") }
            Section {
                Toggle("Move the pointer to a monitor you focus", isOn: $model.movesPointer)
            } footer: { Footnote("Focusing brings one monitor in front of you, at the size that fits your view.") }
        }.formStyle(.grouped)
    }
}

private struct ControlSettings: View {
    @Bindable var model: AppModel
    @State private var windowsAllowed = Windows.isAllowed
    private let shortcuts = [
        ("R", "Bring the monitors to where you look"), ("⇧ R", "The same, level with the horizon"), ("H", "Pause or show the picture"),
        ("1 to 4", "Focus a monitor, again to leave"), ("F", "Focus the monitor you look at"), ("Tab", "Next monitor"),
        ("B", "Quick bar on the monitor you use"), ("P", "Bring the pointer to where you look"), ("G", "Glance at time, agents and music"), ("E", "Crisp text on or off"),
        ("− and =", "Less or more look-ahead"), ("W", "Something went wrong: note this moment"), ("Escape", "Stop, also when Horizon no longer answers"),
    ]
    var body: some View {
        Form {
            Section {
                ForEach(shortcuts, id: \.0) { LabeledContent($0.1, value: "⌃⌥ \($0.0)") }
            } header: { Text("While Horizon is on") } footer: {
                Footnote(model.refusedShortcuts > 0 ? "\(model.refusedShortcuts) of these are used by another app and will not work here." : "You never need these for everyday use.")
            }
            Section {
                Button("Show Horizon’s notes in Finder") {
                    let folder = eventDirectory(data: horizonDataDirectory())
                    NSWorkspace.shared.activateFileViewerSelecting([EventLog.files(in: folder).last ?? folder])
                }
            } footer: { Footnote("Horizon notes what it did, so that a problem can be explained. Never what is on screen, which apps you use or what you type. The notes stay on this Mac, and old ones are deleted.") }
            Section {
                LabeledContent("Send the front window to a monitor", value: "⌃⌥⇧ 1 to 4")
                LabeledContent("Bring it back to this Mac", value: "⌃⌥⇧ 0")
                if !windowsAllowed { Button("Allow Horizon to move windows…") { Windows.request() } }
            } header: { Text("Windows") } footer: {
                Footnote(windowsAllowed ? "Horizon also puts windows back on their monitors when you start again." : "Needs Accessibility. Dragging windows between monitors works without it.")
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
            } header: { Text("Notes in the glasses") } footer: { Footnote("Quiet holds every note back and gives you one summary afterwards.") }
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
        ("Give each monitor its own Spaces", "Turn on “Displays have separate Spaces” under Mission Control, so a full-screen app on one leaves the others alone.", "com.apple.Desktop-Settings.extension"),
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
