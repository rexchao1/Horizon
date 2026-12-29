import AppKit
import HorizonCore
import HorizonRender
import QuartzCore
import SwiftUI

/// Draws every state of the interface to files without showing a window, to review it on a Mac someone is using.
@MainActor
struct Drawings {
    let folder: URL
    init(folder: URL) { self.folder = folder }

    func run(_ model: AppModel?) throws {
        guard let model else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ready = Look(glasses: "XREAL 1S")
        var on = Look(phase: .running, glasses: "XREAL 1S", isGlassesSession: true, settings: [.brightness: 6, .tint: 1, .colourTemperature: 3, .stabilizer: 0, .autoOff: 2, .sleepsWhenTakenOff: 1], chip: 54,
                      outputs: [.init(id: "mac", name: "Mac", symbol: "laptopcomputer"), .init(id: "glasses", name: "Glasses", symbol: "eyeglasses"), .init(id: "pods", name: "AirPods Pro", symbol: "airpodspro")],
                      outputID: "pods", volume: 0.45)
        var idle = ready
        idle.outputs = on.outputs; idle.outputID = on.outputID; idle.volume = on.volume
        func main(_ look: Look, _ name: String, _ size: NSSize = NSSize(width: 1120, height: 760), still: CGImage? = nil) throws {
            model.pretend = look
            try draw(MainView(model: model, still: still), size, name, hasTitleBar: true)
        }
        for l in MonitorLayout.gallery {
            model.selectLayout(l.id)
            try main(idle, "layout-" + l.name.lowercased().replacingOccurrences(of: " ", with: "-"))
        }

        model.selectLayout(MonitorLayout.recommended.id)
        try main(on, "running")
        on.isPaused = true
        model.isPaused = true
        try main(on, "paused")
        model.isPaused = false
        on.isPaused = false
        for (phase, name) in [(SessionPhase.starting(.tracking), "starting"), (.waitingForGlasses(until: 0), "unplugged"), (.failed("macOS did not answer in time."), "failed")] {
            var l = on
            l.phase = phase
            if name == "unplugged" { l.glasses = nil }
            try main(l, name)
        }
        try main(Look(), "glasses-missing")
        try main(Look(glasses: "XREAL 1S", mayRecord: false), "permission-missing")
        var lid = idle
        lid.isLidClosed = true
        try main(lid, "lid-closed")
        lid = on
        lid.isLidClosed = true
        lid.chip = 74
        lid.volume = nil
        lid.settings[.tint] = nil
        lid.outputs += [.init(id: "tv", name: "Living room", symbol: "hifispeaker")]
        lid.remarks = ["The glasses are running at 1920 × 1080 instead of 1920 × 1200, so the picture is slightly soft."]
        try main(lid, "running-lid-closed-hot-remark")

        // What the user made, and a changed built-in layout.
        var p = model.layout.placements[0]
        p = p.sized(58)
        model.update(p)
        model.update(model.layout.makingRoom(for: 0))
        model.commit()
        try main(idle, "changed")
        model.saveCopy(named: "Writing")
        model.selected = 1
        model.saveCopy(named: "Film evening")
        try main(on, "own-layouts")
        try main(on, "smallest", NSSize(width: 920, height: 640))
        try main(Look(glasses: "XREAL 1S", mayRecord: false), "smallest-permission", NSSize(width: 920, height: 640))
        try main(on, "large", NSSize(width: 1600, height: 1000))

        // Bent and see-through, and the bar on a monitor.
        func bar(_ open: QuickControl?, _ name: String, _ look: Look, over: CGPoint? = nil) throws {
            let page = LinearGradient(colors: [.white, Color(white: 0.75), Color(white: 0.1)], startPoint: .leading, endPoint: .trailing)
            try draw(QuickBarView(model: model, slot: 0, open: .constant(open), pointer: over).background(page), QuickBarView.size, "bar-" + name, look: look, model)
        }
        try bar(nil, "closed", on, over: CGPoint(x: 140, y: 40))
        for c in QuickControl.allCases where c.hasValue { try bar(c, c.rawValue, on) }
        var still = on
        still.heldBecause = "Anchor or Ultrawide is on in the glasses, so the picture stays flat."
        try bar(nil, "held", still)
        try bar(.transparency, "held-transparency", still)
        try main(still, "held")
        try draw(MenuPanel(model: model), nil, "menu-held", look: still, model)
        model.selectLayout(MonitorLayout.ultrawide.id)
        try main(on, "ultrawide-flat")
        try main(on, "smallest-ultrawide", NSSize(width: 920, height: 640))
        model.selectLayout(MonitorLayout.four.id)
        model.setCurve(1)
        model.setTransparency(0.3)
        try main(on, "four-curved")
        try main(on, "smallest-four-curved", NSSize(width: 920, height: 640))
        try bar(.curve, "curve-full", on)
        model.setCurve(0)
        model.setTransparency(0)
        model.selectLayout(model.layouts.last!.id)

        try draw(MenuPanel(model: model), nil, "menu-stopped", look: idle, model)
        try draw(MenuPanel(model: model), nil, "menu-running", look: on, model)
        try draw(MenuPanel(model: model), nil, "menu-glasses-missing", look: Look(), model)
        for pane in SettingsView.Pane.allCases { try draw(SettingsView.view(pane, model), NSSize(width: 580, height: 560), "settings-\(pane.rawValue)", look: on, model) }
        try draw(SettingsView.view(.glasses, model), NSSize(width: 580, height: 560), "settings-glasses-missing", look: Look(), model)

        model.selectLayout(MonitorLayout.recommended.id)
        let c = model.session.compositor, target = c.makeOffscreenTarget(optics: .xreal1S)!, b = c.queue.makeCommandBuffer()!
        model.session.scene.turnRehearsal(yaw: 14, pitch: 4)
        c.setNote(NoteCard.make(title: "Checkout redesign is waiting for you", detail: "MacBook Pro", isUrgent: true))
        let f = model.session.scene.frame(at: CACurrentMediaTime())
        c.encode(into: target, buffer: b, panels: f.panels, head: f.head, optics: f.optics, highlighted: f.highlighted, noteOpacity: 1)
        b.commit()
        b.waitUntilCompleted()
        model.showsPreview = true
        try main(Look(phase: .running), "preview", still: Compositor.image(from: target))
        model.showsPreview = false
        try checkUndo(model)
    }

    private func draw(_ view: some View, _ size: NSSize?, _ name: String, look: Look, _ model: AppModel) throws {
        model.pretend = look
        try draw(view, size, name)
    }

    private func draw(_ view: some View, _ size: NSSize?, _ name: String, hasTitleBar: Bool = false) throws {
        let host = NSHostingView(rootView: view)
        let size = size ?? host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: hasTitleBar ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : .borderless, backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setContentSize(size)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        // With the frame around it, to see that nothing lies under the window's buttons.
        let whole: NSView = hasTitleBar ? host.superview ?? host : host
        guard let rep = whole.bitmapImageRepForCachingDisplay(in: whole.bounds) else { return }
        whole.cacheDisplay(in: whole.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
    }

    /// The one thing here that a picture cannot show.
    private func checkUndo(_ model: AppModel) throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undo = undo
        func step(_ act: () -> Void) { undo.beginUndoGrouping(); act(); undo.endUndoGrouping() }
        let before = model.layout
        step { model.removeMonitor(2) }
        let after = model.layout
        step { model.update(model.layout.placements[0].sized(60)); model.commit() }
        undo.undo()
        guard model.layout == after else { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Undo of a resize failed"]) }
        // From another layout it leads back to where the change was made.
        model.selectLayout(MonitorLayout.one.id)
        undo.undo()
        guard model.layout == before else { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Undo of a removal failed"]) }
        undo.redo()
        guard model.layout == after else { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Redo failed"]) }
        // What was deleted or renamed since then is left so.
        model.saveCopy(named: "Kept")
        let kept = model.layout.id
        step { model.removeMonitor(1) }
        model.renameLayout(kept, to: "Renamed")
        undo.undo()
        guard model.layout.name == "Renamed" else { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Undo took back a name"]) }
        step { model.removeMonitor(1) }
        model.deleteLayout(kept)
        undo.undo()
        guard !model.layouts.contains(where: { $0.id == kept }), model.layout.id != kept else { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Undo brought back a deleted layout"]) }
        print("Undo and redo work")
    }
}
