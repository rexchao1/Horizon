import HorizonCore
import SwiftUI

/// Enough for a whole day without the main window.
struct MenuPanel: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let look = model.look
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle().fill(look.statusColour).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(look.status).font(.label).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if !look.mayRecord {
                Text("Horizon needs one permission first. Open Horizon to see which.").font(.detail).foregroundStyle(Dusk.soft).fixedSize(horizontal: false, vertical: true)
            } else if case .failed(let why) = look.phase {
                Text("Horizon could not start. \(why)").font(.detail).foregroundStyle(Dusk.soft).fixedSize(horizontal: false, vertical: true)
            }
            buttons(look)
            // Three rows in sight; more of the user's own are scrolled to.
            if model.layouts.count > 12 { ScrollView(showsIndicators: false) { layouts }.frame(height: 210) } else { layouts }
            HStack(spacing: 8) {
                Text(model.layout.placements.count == 1 ? "1 monitor" : "\(model.layout.placements.count) monitors").font(.label)
                Spacer()
                if look.isRunning {
                    Button { model.run(.bar) } label: { Label("Quick bar", systemImage: "slider.horizontal.3").fixedSize() }.buttonStyle(QuietButton(isOn: model.bar.isOpen, height: 26)).disabled(look.isPaused)
                        .help("Size, height, curve and more, on the monitor itself")
                }
                Button { if let last = model.layout.placements.last { model.removeMonitor(last.slot) } } label: { Image(systemName: "minus").frame(width: 14) }
                    .buttonStyle(QuietButton(height: 26)).disabled(model.layout.placements.count < 2).help("Remove a monitor").accessibilityLabel("Remove a monitor")
                Button { model.addMonitor() } label: { Image(systemName: "plus").frame(width: 14) }
                    .buttonStyle(QuietButton(height: 26)).disabled(model.layout.next == nil).help("Add a monitor").accessibilityLabel("Add a monitor")
            }
            Rectangle().fill(Dusk.line).frame(height: 1)
            GlassesControls(model: model, isShort: true)
            if !model.companion.machines.isEmpty {
                Toggle(isOn: Binding(get: { model.companion.isQuiet }, set: { model.companion.setQuiet($0) })) { Text("Quiet, no notes from agents").font(.label) }.toggleStyle(DuskSwitch())
            }
            Rectangle().fill(Dusk.line).frame(height: 1)
            HStack(spacing: 6) {
                Button("Open Horizon") { dismiss(); openWindow(id: "main"); NSApp.activate() }.buttonStyle(QuietButton(height: 28))
                Button { dismiss(); openSettings(); NSApp.activate() } label: { Image(systemName: "gearshape") }.buttonStyle(QuietButton(height: 28)).help("Settings").accessibilityLabel("Settings")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(QuietButton(height: 28)).help("Stops Horizon and puts everything back")
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(LinearGradient(stops: [.init(color: Dusk.zenith, location: 0), .init(color: Dusk.sky, location: 1)], startPoint: .top, endPoint: .bottom))
        .foregroundStyle(Dusk.text)
        .tint(Dusk.light)
        .environment(\.colorScheme, .dark)
    }

    private var layouts: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(model.layouts) { LayoutTile(model: model, layout: $0, pictureHeight: 28, isFull: false) }
        }
    }

    @ViewBuilder private func buttons(_ look: Look) -> some View {
        if look.isActive {
            HStack(spacing: 8) {
                Button { model.run(.pause) } label: { Label(look.isPaused ? "Show" : "Pause", systemImage: look.isPaused ? "play.fill" : "pause.fill") }
                    .buttonStyle(QuietButton(isOn: look.isPaused, fills: true)).disabled(!look.isRunning)
                Button { model.run(.recenter) } label: { Label("Recenter", systemImage: "scope") }.buttonStyle(QuietButton(fills: true)).disabled(!look.isRunning)
                Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(QuietButton(fills: true)).disabled(look.phase == .stopping)
            }
        } else {
            Button(look.glasses == nil ? "Try it on this Mac" : "Start") {
                model.start()
                // Without glasses the picture is in the window.
                if look.glasses == nil { model.showsPreview = true; dismiss(); openWindow(id: "main"); NSApp.activate() }
            }
            .buttonStyle(LightButton(fills: true)).disabled(!look.mayRecord)
        }
    }
}
