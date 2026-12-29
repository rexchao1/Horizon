import HorizonCore
import HorizonRender
import HorizonSystem
import SwiftUI

struct MainView: View {
    @Bindable var model: AppModel
    /// Set only when drawing the interface to a file, where Metal cannot appear.
    var still: CGImage?
    @State private var isNaming = false
    @State private var newName = ""
    @State private var horizon: CGFloat = 440
    /// Permissions and the lid change without telling anyone, so look again when the user comes back.
    @State private var looks = 0
    @Environment(\.undoManager) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = looks
        let look = model.look
        ZStack(alignment: .top) {
            SkyBackground(horizon: horizon)
            VStack(spacing: 0) {
                header(look).padding(.trailing, 20).padding(.leading, 88).frame(height: 50)
                LayoutStrip(model: model) { newName = ""; isNaming = true }.padding(.horizontal, 20)
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 10) {
                        notices(look)
                        stage(look)
                        bar(look)
                    }
                    ViewThatFits(in: .vertical) {
                        GlassesControls(model: model).padding(16)
                        ScrollView(showsIndicators: false) { GlassesControls(model: model).padding(16) }
                    }
                    .frame(width: 252).shelf()
                }
                .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 20)
            }
        }
        .coordinateSpace(.named("window"))
        .ignoresSafeArea()
        .foregroundStyle(Dusk.text)
        .tint(Dusk.light)
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 920, minHeight: 640)
        .onAppear { if let undo { model.undo = undo } }
        .onChange(of: undo) { _, new in if let new { model.undo = new } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in looks += 1 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in looks += 1 }
        .alert("Save these monitors as", isPresented: $isNaming) {
            TextField("Name", text: $newName)
            Button("Save") { model.saveCopy(named: newName) }.disabled(newName.isBlank)
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Start, pause and stop

    private func header(_ look: Look) -> some View {
        HStack(spacing: 8) {
            Circle().fill(look.statusColour).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(look.status).font(.label).foregroundStyle(Dusk.text).lineLimit(1).contentTransition(.opacity)
            Spacer(minLength: 12)
            if look.isRunning {
                Button { model.run(.bar) } label: { Label("Quick bar", systemImage: "slider.horizontal.3") }.buttonStyle(QuietButton(isOn: model.bar.isOpen)).disabled(look.isPaused)
                    .help("Size, height, curve, lean and more, in the glasses themselves. ⌃⌥B")
                Button { model.run(.recenter) } label: { Label("Recenter", systemImage: "scope") }.buttonStyle(QuietButton())
                    .help("Brings the monitors to where you look")
                Button { model.run(.pause) } label: { Label(look.isPaused ? "Show picture" : "Pause", systemImage: look.isPaused ? "play.fill" : "pause.fill") }
                    .buttonStyle(QuietButton(isOn: look.isPaused)).help("Clears the glasses. Your monitors and windows stay as they are.")
            }
            WayOutHint().padding(.horizontal, 6)
            if look.isActive {
                Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(QuietButton()).disabled(look.phase == .stopping).help("Takes the monitors away and puts everything back")
            } else {
                Button(look.glasses == nil ? "Try it on this Mac" : "Start") {
                    model.start()
                    if look.glasses == nil { model.showsPreview = true }
                }
                // Without the permission it could not work, so the one thing to press is Allow.
                .buttonStyle(LightButton()).disabled(!look.mayRecord)
                .help(look.glasses == nil ? "Adds the monitors to this Mac and shows here what the glasses would show" : "Hangs your monitors around you")
            }
        }
    }

    // MARK: Things to know

    @ViewBuilder private func notices(_ look: Look) -> some View {
        if !look.mayRecord {
            Notice(symbol: "rectangle.dashed.badge.record", title: "One permission first",
                   text: "macOS calls it Screen Recording. Horizon needs it to show your monitors in the glasses. Nothing is recorded or sent. macOS may ask you to open Horizon again.") {
                Button("Allow…") { ScreenRecording.request() }.buttonStyle(LightButton())
            }
        } else if case .failed(let why) = look.phase {
            Notice(symbol: "arrow.uturn.backward.circle", title: "Horizon could not start", text: "\(why) Everything is back as it was.") {
                Button("Try again") { model.start() }.buttonStyle(QuietButton())
            }
        } else if look.glasses == nil, !look.isActive {
            Notice(symbol: "eyeglasses", title: "Plug in your glasses when you are ready", text: "You can arrange your monitors now. Horizon notices the glasses by itself.") {
                SettingsLink { Text("Not found?") }.buttonStyle(QuietButton())
            }
        } else if case .waitingForGlasses = look.phase {
            Notice(symbol: "cable.connector", title: "The glasses are unplugged", text: "Plug them in again and everything goes on where it was.") {}
        } else if look.isLidClosed, !look.isActive {
            Notice(symbol: "laptopcomputer", title: "The lid is closed, and that is fine", text: "Press Start and the monitor ahead of you becomes the Mac's main one.") {}
        }
        ForEach(look.remarks.prefix(2), id: \.self) { Notice(symbol: "info.circle", title: nil, text: $0) {} }
    }

    // MARK: The map

    @ViewBuilder private func stage(_ look: Look) -> some View {
        Group {
            if model.showsPreview { PreviewStage(session: model.session, still: still) } else { LiveMap(model: model, isDimmed: look.isRunning && look.isPaused) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { g in g.frame(in: .named("window")).minY + g.size.height * SkyMap.horizon } action: { horizon = $0 }
        .overlay(alignment: .topLeading) { if !model.showsPreview { title } }
        .overlay(alignment: .bottomLeading) { if !model.showsPreview { legend(look) } }
        .overlay(alignment: .bottomTrailing) { if !model.showsPreview { TidyButton(model: model, height: 28) } }
        .overlay(alignment: .topTrailing) {
            Button { model.showsPreview.toggle() } label: { Label(model.showsPreview ? "Back to the map" : "Preview", systemImage: model.showsPreview ? "map" : "eye") }
                .buttonStyle(QuietButton(height: 28)).help("Shows what the glasses show").padding(.top, 2)
        }
    }

    private func legend(_ look: Look) -> some View {
        let isLive = look.isShown
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2.5).strokeBorder(isLive ? Dusk.text : Dusk.light, style: StrokeStyle(lineWidth: 1, dash: isLive ? [] : [2, 2])).frame(width: 18, height: 12)
            Text(isLive ? "What you see now" : "What you see without turning your head")
            if model.layout.next == nil { Text("Four monitors is the most.").padding(.leading, 8) }
        }
        .font(.detail).foregroundStyle(Dusk.soft).allowsHitTesting(false)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.layout.name).font(.title).accessibilityAddTraits(.isHeader)
            if LayoutStore.isChanged(model.layout) {
                HStack(spacing: 6) {
                    Button("Put back") { model.putLayoutBack() }.buttonStyle(QuietButton(height: 26)).help("The layout as it came")
                    Button("Save as mine…") { newName = ""; isNaming = true }.buttonStyle(QuietButton(height: 26))
                }
            }
        }
        .padding(.top, 2)
    }

    // MARK: What is chosen

    private func bar(_ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                chosen(look, isTight: false)
                chosen(look, isTight: true)
            }
            HStack(spacing: 24) {
                ForEach([QuickControl.size, .curve, .lean]) { c in
                    // Beside each other there would be little left of the sliders in a small window.
                    VStack(spacing: 5) {
                        HStack {
                            Text(c.title).font(.label)
                            Spacer(minLength: 4)
                            Text(model.words(c)).font(.detail.monospacedDigit())
                        }
                        .foregroundStyle(Dusk.soft).lineLimit(1).accessibilityHidden(true)
                        QuickSlider(model: model, control: c)
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity).shelf()
    }

    private func chosen(_ look: Look, isTight: Bool) -> some View {
        HStack(spacing: isTight ? 8 : 12) {
            Text("Monitor").font(.label).foregroundStyle(Dusk.soft).fixedSize().accessibilityHidden(true)
            MonitorChoice(model: model)
            Spacer(minLength: 0)
            TextSizeMenu(model: model, placements: model.chosen, optics: model.session.scene.optics)
            if let slot = model.selected {
                if look.isRunning { AppsMenu(session: model.session, slot: slot, isTight: isTight) }
                if model.layout.placements.count > 1 {
                    Button { model.removeMonitor(slot) } label: { if isTight { Image(systemName: "trash") } else { Label("Remove", systemImage: "trash") } }
                        .buttonStyle(QuietButton(height: 30)).help("Remove this monitor").accessibilityLabel("Remove monitor \(slot + 1)")
                }
            }
        }
        .frame(height: 30)
    }
}

private struct TextSizeMenu: View {
    let model: AppModel
    let placements: [Placement]
    let optics: Optics
    private func with(_ r: Resolution?) {
        guard let r else { return }
        for var p in placements { p.resolution = r; model.update(p) }
        model.commit("Change text size")
    }
    /// Nil while they differ.
    private var resolution: Resolution? { placements.first.flatMap { f in placements.allSatisfy { $0.resolution == f.resolution } ? f.resolution : nil } }
    static let names: [(Resolution, String)] = [(.large, "Large text"), (.comfortable, "Medium text"), (.standard, "Small text"), (.spacious, "Tiny text")]

    var body: some View {
        let isSmall = placements.contains { $0.pixelsPerPoint(optics) < 0.8 }
        HStack(spacing: 8) {
            Menu {
                Picker("Text size", selection: Binding(get: { resolution }, set: { with($0) })) {
                    ForEach(Self.names, id: \.0) { r, name in
                        // Of an ultrawide one twice as wide. Verbatim, or it would read 1,920 × 1,200.
                        let wide = placements.count == 1 && placements[0].shape == .ultrawide ? r.pointsWide * 2 : r.pointsWide
                        Text(verbatim: "\(name), \(wide) × \(r.pointsHigh)").tag(Resolution?.some(r))
                    }
                }.pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "textformat.size")
                    Text(Self.names.first { $0.0 == resolution }?.1 ?? "Mixed text")
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).foregroundStyle(Dusk.soft)
                }.accessibilityElement(children: .combine)
            }
            .menuStyle(.button).buttonStyle(QuietButton(height: 30)).menuIndicator(.hidden).fixedSize()
            .help("How large text is, and how much fits").accessibilityLabel("Text size")
            if isSmall {
                Image(systemName: "eye.trianglebadge.exclamationmark").foregroundStyle(Dusk.light)
                    .help("Small text will be hard to read. Make the monitor larger, or choose larger text.")
                    .accessibilityLabel("Small text will be hard to read. Make the monitor larger, or choose larger text.")
            }
        }
    }
}

/// Said beside Start and Stop, so that it is known before it is needed.
struct WayOutHint: View {
    var body: some View {
        Text("⌃⌥ Escape ends it").font(.detail).foregroundStyle(Dusk.soft).lineLimit(1).fixedSize()
            .help("Works in every app, and also when Horizon no longer answers. Your screens come back as they were.")
    }
}

/// Fills a monitor without having to find it with the pointer first.
private struct AppsMenu: View {
    let session: Session
    let slot: Int
    var isTight: Bool
    @State private var apps: [Windows.App] = []
    var body: some View {
        Menu {
            if !Windows.isAllowed { Button("Allow Horizon to move windows…") { Windows.request() } }
            ForEach(apps) { a in Button(a.name) { session.bring(a, to: slot) } }
        } label: { Label(isTight ? "App" : "Bring an app", systemImage: "macwindow.badge.plus") }
            .menuStyle(.button).buttonStyle(QuietButton(height: 30)).menuIndicator(.hidden).fixedSize()
            .help("Moves an app's windows onto this monitor").accessibilityLabel("Bring an app to this monitor")
            .onHover { if $0 { apps = Windows.open() } }
            .onAppear { apps = Windows.open() }
    }
}

/// One sentence or two, calm, with at most one thing to do.
private struct Notice<Action: View>: View {
    let symbol: String, title: String?, text: String
    @ViewBuilder var action: Action
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(Dusk.light).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let title { Text(title).font(.heading) }
                Text(text).font(.detail).foregroundStyle(title == nil ? Dusk.text : Dusk.soft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action
        }
        .padding(.horizontal, 14).padding(.vertical, 10).shelf(12)
        .accessibilityElement(children: .contain)
    }
}

/// The same picture the glasses get, turned by dragging.
private struct PreviewStage: View {
    let session: Session
    var still: CGImage?
    @State private var from: (yaw: Double, pitch: Double)?

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { g in
                Group {
                    if let still { Image(decorative: still, scale: 2).resizable() } else if session.isGlassesSession, session.isActive {
                        // Drawing it twice would only cost the glasses frames.
                        Text("The picture is in the glasses.").font(.label).foregroundStyle(Dusk.soft).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else { PreviewSurface(session: session) }
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    if from == nil { from = session.scene.rehearsal }
                    let perPoint = session.scene.optics.horizontalFOVDegrees / g.size.width
                    session.scene.turnRehearsal(yaw: from!.yaw - d.translation.width * perPoint, pitch: from!.pitch + d.translation.height * perPoint)
                }.onEnded { _ in from = nil })
            }
            .aspectRatio(1.6, contentMode: .fit)
            .background(.black)
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Dusk.line))
            Text(session.isGlassesSession && session.isActive && still == nil ? "Preview works while the glasses are not in use." : "This is all the glasses show at once. Drag to turn your head.").font(.detail).foregroundStyle(Dusk.soft)
        }
        .padding(.top, 38)
    }
}

private struct PreviewSurface: NSViewRepresentable {
    let session: Session
    func makeNSView(context: Context) -> SurfaceView {
        let scene = session.scene
        return SurfaceView(compositor: session.compositor, maximumRate: 60) { scene.frame(at: $0) }
    }
    func updateNSView(_ view: SurfaceView, context: Context) {}
    static func dismantleNSView(_ view: SurfaceView, coordinator: ()) { view.stop() }
}
