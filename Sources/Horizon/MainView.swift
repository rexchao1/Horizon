import HorizonCore
import HorizonRender
import HorizonSystem
import SwiftUI

struct MainView: View {
    @Bindable var model: AppModel
    /// Set only when drawing the interface to a file, where Metal cannot appear.
    var still: CGImage?
    @State private var showsPreview = false
    @State private var naming = false
    @State private var newName = ""

    init(model: AppModel, still: CGImage? = nil, showsPreview: Bool = false) {
        self.model = model
        self.still = still
        _showsPreview = State(initialValue: showsPreview)
    }

    var body: some View {
        ZStack {
            SkyBackground(horizon: SkyMap.horizon * 0.74 + 0.075)
            VStack(spacing: 0) {
                header.padding(.horizontal, 24).frame(height: 60)
                stage
                Spacer(minLength: 0)
                message
                controls.padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 12)
            }
        }
        .foregroundStyle(Dusk.text)
        .tint(Dusk.light)
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 880, minHeight: 620)
        .alert("Save this layout as", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") { if !newName.isEmpty { model.saveCopy(named: newName) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Menu {
                ForEach(model.layouts) { l in Button(l.name) { model.selectLayout(l.id) } }
                Divider()
                Button("Save as New Layout…") { newName = ""; naming = true }
                Button("Delete “\(model.layout.name)”", role: .destructive) { model.deleteLayout() }.disabled(model.layouts.count < 2)
            } label: {
                HStack(spacing: 6) {
                    Text(model.layout.name).font(.system(size: 17, weight: .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Dusk.soft)
                }
            }
                .menuStyle(.button).buttonStyle(.plain).fixedSize()
                .help("Choose a layout")
            Spacer()
            status
            Picker("View", selection: $showsPreview) {
                Text("Layout").tag(false)
                Text("Preview").tag(true)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }

    private var status: some View {
        let s = model.session
        let text: String = switch s.phase {
        case .idle, .failed: s.glasses.map { "\($0.name) connected" } ?? "Glasses not connected"
        case .starting(let step):
            switch step {
            case .virtualDisplays: "Adding monitors…"
            case .arrangement: "Arranging…"
            case .capture: "Connecting pictures…"
            case .tracking: "Finding head motion, hold still…"
            case .presentation: "Opening…"
            }
        case .running: s.isGlassesSession ? "On, in the glasses" : "On, in Preview"
        case .waitingForGlasses: "Glasses unplugged. Keeping your windows for 30 seconds."
        case .stopping: "Putting everything back…"
        }
        return Text(text).font(.system(size: 13)).foregroundStyle(Dusk.soft)
    }

    @ViewBuilder private var stage: some View {
        if showsPreview {
            PreviewStage(session: model.session, still: still).padding(.horizontal, 24)
        } else {
            LiveMap(model: model)
        }
    }

    @ViewBuilder private var message: some View {
        let s = model.session
        VStack(spacing: 6) {
            if s.needsScreenRecording {
                HStack(spacing: 12) {
                    Text("To show monitors in the glasses, Horizon needs Screen Recording. It records nothing.")
                    Button("Allow…") { ScreenRecording.request() }
                }
            }
            if case .failed(let why) = s.phase { Text("Horizon could not start. \(why) Everything has been put back.") }
            if let advice = s.advice { Text(advice) }
            if let motion = s.motionAdvice { Text(motion) }
            if s.isActive, let windows = s.windowAdvice { Text(windows) }
            if let conflict = model.glassesState.trackingConflict, s.scene.trackingMode == .around { Text(conflict) }
            if let p = model.saveProblem { Text(p) }
            if let p = model.companion.problem { Text(p) }
        }
        .font(.system(size: 13)).foregroundStyle(Dusk.light).multilineTextAlignment(.center)
        .frame(maxWidth: 680).padding(.horizontal, 24)
    }

    private var controls: some View {
        HStack(alignment: .bottom, spacing: 28) {
            if let p = model.layout.placements.first(where: { $0.slot == model.selected }) { inspector(p) }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Held still by").font(.system(size: 13)).foregroundStyle(Dusk.soft)
                    Picker("Held still by", selection: $model.mode) {
                        Text("Horizon").tag(TrackingMode.around)
                        Text("Glasses").tag(TrackingMode.steady)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Text(model.mode == .around ? "All monitors around you.\nSet the glasses to Follow." : "Steadiest. Set the glasses to Anchor,\nand Ultrawide for two monitors.")
                    .font(.system(size: 12)).foregroundStyle(Dusk.soft).multilineTextAlignment(.trailing).fixedSize()
                if model.session.isActive {
                    Button("Stop") { model.stop() }.buttonStyle(LightButton()).disabled(model.session.phase == .stopping)
                        .help("Control-Option-Escape works anywhere")
                } else {
                    Button(model.session.glasses == nil ? "Start in Preview" : "Start") { model.start(); if model.session.glasses == nil { showsPreview = true } }
                        .buttonStyle(LightButton())
                        .help("Adds the monitors to this Mac until you stop")
                }
            }
        }
    }

    private func inspector(_ p: Placement) -> some View {
        let optics = model.session.scene.optics
        func set(_ change: (inout Placement) -> Void) { var q = p; change(&q); model.update(q) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Monitor \(p.slot + 1)").font(.system(size: 14, weight: .semibold))
                Picker("Text size", selection: Binding(get: { p.resolution }, set: { r in set { $0.resolution = r }; model.commit() })) {
                    Text("Largest text, 1440 × 900").tag(Resolution.large)
                    Text("Larger text, 1680 × 1050").tag(Resolution.comfortable)
                    Text("Standard, 1920 × 1200").tag(Resolution.standard)
                    Text("More space, 2560 × 1600").tag(Resolution.spacious)
                }.labelsHidden().frame(width: 216)
                Text(legibility(p, optics)).font(.system(size: 12)).foregroundStyle(p.pixelsPerPoint(optics) < 0.8 ? Dusk.light : Dusk.soft)
            }
            HStack(spacing: 14) {
                if model.session.phase == .running { AppsMenu(session: model.session, slot: p.slot) }
                if model.layout.placements.count > 1 { Button("Remove monitor") { model.removeMonitor(p.slot) } }
            }
            HStack(spacing: 22) {
                slider("Size", p.width, 0.5...3.2) { v in set { $0.width = v } } text: { String(format: "%.1f m", $0) }
                slider("Distance", p.distance, 0.8...4) { v in set { $0.distance = v } } text: { String(format: "%.1f m", $0) }
            }
        }
    }

    private func legibility(_ p: Placement, _ optics: Optics) -> String {
        let r = p.pixelsPerPoint(optics)
        if r < 0.8 { return "Small text will be hard to read" }
        return p.width > optics.fillingWidth(distance: p.distance) * 1.01 ? "Wider than your view" : "Text is sharp"
    }

    private func slider(_ name: String, _ value: Double, _ range: ClosedRange<Double>, _ set: @escaping (Double) -> Void, text: @escaping (Double) -> String) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 13)).foregroundStyle(Dusk.soft)
            Slider(value: Binding(get: { value }, set: set), in: range) { editing in if !editing { model.commit() } }.frame(width: 130).accessibilityLabel(name)
            Text(text(value)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Dusk.soft).frame(width: 42, alignment: .leading)
        }
    }
}

/// Fills a monitor without having to find it with the pointer first.
private struct AppsMenu: View {
    let session: Session
    let slot: Int
    @State private var apps: [Windows.App] = []
    var body: some View {
        Menu("Bring an app here") {
            if !Windows.isAllowed { Button("Allow Horizon to move windows…") { Windows.request() } }
            ForEach(apps) { a in Button(a.name) { session.bring(a, to: slot) } }
        }
        .fixedSize()
        .onHover { if $0 { apps = Windows.open() } }
        .onAppear { apps = Windows.open() }
    }
}

/// Follows the head at a gentle rate, and only while there is a head to follow.
private struct LiveMap: View {
    @Bindable var model: AppModel
    var body: some View {
        let live = model.session.phase == .running && model.session.isGlassesSession
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !live)) { _ in
            let scene = model.session.scene
            let q = scene.headInLayout(at: CACurrentMediaTime())
            SkyMap(layout: model.layout, selected: $model.selected, head: q, optics: scene.optics, isLive: live,
                   onMove: { model.update($0) }, onCommit: { model.commit() }, onAdd: { model.addMonitor() })
        }
        .frame(maxHeight: .infinity)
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
                        Text("The picture is in the glasses.").foregroundStyle(Dusk.soft).frame(maxWidth: .infinity, maxHeight: .infinity)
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
            .clipShape(.rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Dusk.soft.opacity(0.25)))
            Text("This is everything the glasses show at once. Drag to turn your head.").font(.system(size: 12)).foregroundStyle(Dusk.soft)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
