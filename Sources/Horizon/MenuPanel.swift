import AppKit
import HorizonCore
import HorizonSystem
import SwiftUI

/// Enough for a whole day without the main window: the monitors, what is chosen of them, and what counts for the whole picture.
/// Nothing in it comes or goes with the choice, so that what is under the pointer stays there.
struct MenuPanel: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    @State private var horizon: CGFloat = 170

    static let width: CGFloat = 400
    private static let mapHeight: CGFloat = 204

    var body: some View {
        let look = model.look
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                status(look)
                if !look.isActive { start(look) }
            }
            .padding(.horizontal, 16).padding(.top, 14)
            LiveMap(model: model, isDimmed: look.isRunning && look.isPaused, isHidden: !model.menu.isSeen)
                .padding(.horizontal, 12).frame(height: Self.mapHeight).padding(.top, 6)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("panel")).minY + Self.mapHeight * SkyMap.horizon } action: { horizon = $0 }
            VStack(alignment: .leading, spacing: 16) {
                chosen(look)
                actions(look)
                LayoutStrip(model: model)
                picture(look)
                footer
            }
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)
        }
        .frame(width: Self.width)
        .coordinateSpace(.named("panel"))
        .background { SkyBackground(horizon: horizon) }
        .background(MenuWindowReader(menu: model.menu))
        // The Edit menu belongs to the main window, so the panel hears these itself.
        .background {
            Group {
                Button("Undo") { model.undo?.undo() }.keyboardShortcut("z")
                Button("Redo") { model.undo?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            .opacity(0).accessibilityHidden(true)
        }
        .foregroundStyle(Dusk.text)
        .tint(Dusk.light)
        .environment(\.colorScheme, .dark)
    }

    // MARK: On and off

    private func status(_ look: Look) -> some View {
        HStack(spacing: 8) {
            Circle().fill(look.statusColour).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(look.shortStatus).font(.label).lineLimit(1)
            Spacer(minLength: 0)
            if look.isRunning {
                Button { model.run(.pause) } label: { Label(look.isPaused ? "Show" : "Pause", systemImage: look.isPaused ? "play.fill" : "pause.fill") }
                    .buttonStyle(QuietButton(isOn: look.isPaused, height: 28)).help(look.isPaused ? "Shows the monitors again" : "Clears the glasses. Your monitors and windows stay as they are.")
            }
            if look.isActive {
                Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(QuietButton(height: 28)).disabled(look.phase == .stopping)
                    .help("Takes the monitors away and puts everything back")
            }
        }
        .frame(height: 28)
    }

    /// The one thing to press while off.
    @ViewBuilder private func start(_ look: Look) -> some View {
        if !look.mayRecord {
            Text("macOS must allow Horizon to show your monitors in the glasses. Nothing is recorded or sent.").font(.detail).foregroundStyle(Dusk.soft).fixedSize(horizontal: false, vertical: true)
            Button("Allow…") { ScreenRecording.request() }.buttonStyle(LightButton(fills: true))
        } else {
            if case .failed(let why) = look.phase { Text("Horizon could not start. \(why)").font(.detail).foregroundStyle(Dusk.soft).fixedSize(horizontal: false, vertical: true) }
            Button(look.glasses == nil ? "Try it on this Mac" : "Start") {
                model.start()
                // Without glasses the picture is in the window.
                if look.glasses == nil { model.showsPreview = true; dismiss(); openWindow(id: "main"); NSApp.activate() }
            }
            .buttonStyle(LightButton(fills: true))
        }
    }

    // MARK: The monitors

    private func chosen(_ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Monitor").font(.label).frame(width: ControlRow<EmptyView>.nameWidth, alignment: .leading).accessibilityHidden(true)
                MonitorChoice(model: model).disabled(look.heldBecause != nil)
            }
            .frame(height: 26)
            if let why = look.heldBecause {
                // In the place of what would do nothing now.
                Text(why).font(.detail).foregroundStyle(Dusk.soft).fixedSize(horizontal: false, vertical: true).frame(height: 82, alignment: .topLeading)
            } else {
                ForEach([QuickControl.size, .curve, .lean]) { c in ControlRow(name: c.title, words: model.words(c)) { QuickSlider(model: model, control: c) } }
            }
        }
    }

    private func actions(_ look: Look) -> some View {
        HStack(spacing: 8) {
            TidyButton(model: model, fills: true, height: 32)
            // Nothing hangs yet that could be brought here.
            if look.isActive {
                Button { model.run(.recenter) } label: { Label("Recenter", systemImage: "scope") }.buttonStyle(QuietButton(fills: true, height: 32)).disabled(!look.isRunning)
                    .help("Brings the monitors to where you look")
            }
            Button { model.undo?.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 18) }.buttonStyle(QuietButton(height: 32)).disabled(!model.canUndo)
                .help("Takes back the last change").accessibilityLabel("Undo")
        }
    }

    // MARK: The whole picture

    /// What changes with the light and the noise around. The rest of the glasses' settings is in the main window.
    private func picture(_ look: Look) -> some View {
        VStack(spacing: 8) {
            ControlRow(name: "Brightness", words: look.brightnessInWords) { BrightnessSlider(model: model) }
            ControlRow(name: "Transparency", words: model.words(.transparency)) { QuickSlider(model: model, control: .transparency) }
            ControlRow(name: "Volume", words: look.volumeInWords) { VolumeSlider(model: model) }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button("Open Horizon") { dismiss(); openWindow(id: "main"); NSApp.activate() }.buttonStyle(QuietButton(height: 28)).fixedSize()
            Button { dismiss(); openSettings(); NSApp.activate() } label: { Image(systemName: "gearshape") }.buttonStyle(QuietButton(height: 28)).help("Settings").accessibilityLabel("Settings")
            Spacer(minLength: 0)
            WayOutHint()
            Spacer(minLength: 0)
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(QuietButton(height: 28)).help("Stops Horizon and puts everything back")
        }
    }
}

/// The window macOS puts the panel in. There is no word from macOS when it opens or closes, so it is asked.
@MainActor @Observable
final class MenuWindow {
    @ObservationIgnored fileprivate weak var window: NSWindow?
    /// Asked at the moment it matters, so that a missed message can hold nothing up.
    var isOpen: Bool { pretends ?? window?.isVisible ?? false }
    /// Set only by tests.
    @ObservationIgnored var pretends: Bool?
    /// For drawing only: a map nobody sees need not follow the head.
    fileprivate(set) var isSeen = true
}

private struct MenuWindowReader: NSViewRepresentable {
    let menu: MenuWindow
    final class Reader: NSView {
        var kept: MenuWindow?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            kept?.window = window
            NotificationCenter.default.addObserver(self, selector: #selector(look), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        @objc private func look() { if let window, let kept, case let seen = window.occlusionState.contains(.visible), seen != kept.isSeen { kept.isSeen = seen } }
    }
    func makeNSView(context: Context) -> Reader { let r = Reader(); r.kept = menu; return r }
    func updateNSView(_ view: Reader, context: Context) {}
}
