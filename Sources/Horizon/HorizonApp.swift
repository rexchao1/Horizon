import AppKit
import HorizonCore
import HorizonRender
import HorizonSystem
import SwiftUI

@main
struct HorizonApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Horizon", id: "main") {
            if let model = delegate.model { MainView(model: model) } else { Text(delegate.failure ?? "").padding(40) }
        }
        .defaultSize(width: 1040, height: 720)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandMenu("Horizon Session") {
                Button("Start") { delegate.model?.start() }.keyboardShortcut("b").disabled(delegate.model?.session.isActive ?? true)
                Button("Stop") { delegate.model?.stop() }.keyboardShortcut(".").disabled(!(delegate.model?.session.isActive ?? false))
                Divider()
                Button("Recenter") { delegate.model?.run(.recenter) }.keyboardShortcut("r")
            }
        }
        Settings { if let model = delegate.model { SettingsView(model: model) } }
        MenuBarExtra("Horizon", systemImage: "sun.horizon") {
            if let model = delegate.model { MenuItems(model: model) }
        }
    }
}

private struct MenuItems: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        if model.session.isActive {
            Button("Stop") { model.stop() }
            Button("Recenter") { model.run(.recenter) }
        } else { Button("Start") { model.start() } }
        Toggle("Quiet", isOn: Binding(get: { model.companion.isQuiet }, set: { model.companion.setQuiet($0) }))
        Divider()
        Button("Open Horizon") { openWindow(id: "main"); NSApp.activate() }
        SettingsLink()
        Button("Quit Horizon") { NSApp.terminate(nil) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var model: AppModel?
    private(set) var failure: String?
    private var signals: [DispatchSourceSignal] = []
    private var quitting = false

    override init() {
        super.init()
        let environment = ProcessInfo.processInfo.environment
        let directory = environment["HORIZON_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL.applicationSupportDirectory.appending(path: "Horizon", directoryHint: .isDirectory)
        // Tests and drawings never touch the user's own settings.
        let defaults = environment["HORIZON_DATA_DIR"] == nil ? .standard : UserDefaults(suiteName: "app.horizon.test.\(getpid())")!
        do { model = try AppModel(directory: directory, defaults: defaults) } catch { failure = "Horizon cannot run on this Mac. \(error.localizedDescription)" }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before any window exists, so nothing appears on screen.
        if let i = CommandLine.arguments.firstIndex(of: "--render-ui"), i + 1 < CommandLine.arguments.count {
            NSApp.setActivationPolicy(.prohibited)
            do { try drawInterface(to: URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)) } catch { print(error); exit(1) }
            exit(0)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model?.start(at: true)
        // Ctrl-C, kill and logout all go through the same orderly stop.
        for s in [SIGINT, SIGTERM, SIGHUP] {
            signal(s, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: s, queue: .main)
            // Through the run loop: AppKit waits inside terminate, and waiting inside a main queue block
            // would hold up the very work it waits for.
            source.setEventHandler { RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } } }
            source.resume()
            signals.append(source)
        }
        if CommandLine.arguments.contains("--check-session") { Task { await checkSession() } }
        if let i = CommandLine.arguments.firstIndex(of: "--eval"), let model { Task { await Evaluation(model).run(Array(CommandLine.arguments[(i + 1)...])) } }
    }

    /// Runs the real session twice on this Mac's displays, then leaves the third running for a kill to end.
    private func checkSession() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let model else { exit(1) }
        model.selectLayout(MonitorLayout.presets[1].id) // Desk: four monitors
        let s = model.session, before = Displays.snapshot()
        func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
            let end = CACurrentMediaTime() + seconds
            while CACurrentMediaTime() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        func check(_ name: String, _ ok: Bool) { print("\(ok ? "PASS" : "FAIL") \(name)") }
        print("Settings: \(s.tuningDescription)")
        // In the middle of making the monitors, of arranging, and of starting the streams.
        for delay in [60, 250, 450, 700] {
            model.start()
            try? await Task.sleep(for: .milliseconds(delay))
            let phase = s.phase
            await s.stopAndWait()
            try? await Task.sleep(for: .seconds(1))
            check("stopped \(delay) ms into the start (\(phase)): displays exactly as before", Displays.snapshot() == before)
        }
        var starts: [Double] = []
        for round in 1...3 {
            model.start()
            let ran = await until(20) { s.phase == .running }
            // The first one is there; the others follow.
            let all = await until(6) { s.monitorIDs.count == model.layout.placements.count }
            check("round \(round): running with \(s.monitorIDs.count) monitors, phase \(s.phase)", ran && all)
            print("     start: \(s.startTimes)")
            print("     each monitor, made + set up: \(s.monitorAnswerTimes)")
            if ran, let total = s.startTimes.marks.last(where: { $0.name == "running" })?.milliseconds {
                starts.append(total)
                check("in under 1.0 s: \(Int(total)) ms", total < 1000)
                check("every monitor had sent a picture by then", s.startTimes.marks.contains { $0.name == "every first picture" })
            }
            check("no shortcut refused", model.refusedShortcuts == 0)
            check("the Mac's own display did not move", CGDisplayBounds(before.main).origin == .zero && CGMainDisplayID() == before.main)
            guard ran else { break }
            // Longer than macOS takes to arrange things over when it does so late.
            try? await Task.sleep(for: .seconds(2))
            check("the arrangement still holds 2 s later", s.arrangementHolds)
            print("     since the start: \(s.startTimes)")
            check("every monitor sends a picture", await until(4) { s.captureStatistics.count == s.monitorIDs.count && s.captureStatistics.values.allSatisfy { $0.frames > 0 } })
            if round == 3 {
                print("     starts: \(starts.map { "\(Int($0))" }.joined(separator: ", ")) ms")
                print("READY \(getpid())")
                return
            }
            s.focus(1)
            try? await Task.sleep(for: .seconds(1))
            check("focus and pointer reach monitor 2", s.scene.focusedSlot == 1 && s.slotUnderPointer() == 1)
            if round == 2, var p = model.layout.placements.first(where: { $0.slot == 1 }) {
                p.resolution = .comfortable
                model.update(p)
                let id = s.monitorIDs[1]!
                check("a new resolution applies while running", await until(5) { CGDisplayBounds(id).width == 1680 })
                try? await Task.sleep(for: .seconds(1))
                check("and its picture goes on", s.captureStatistics.count == 4 && s.advice == nil)
            }
            if round == 1 {
                let kept = s.monitorIDs[0]
                model.removeMonitor(3)
                check("a monitor can be removed while running", await until(6) { s.monitorIDs.count == 3 && s.captureStatistics.count == 3 })
                model.addMonitor()
                check("and one added, with a picture", await until(8) { s.monitorIDs.count == 4 && s.captureStatistics.count == 4 && s.captureStatistics.values.allSatisfy { $0.frames > 0 } })
                check("the others stayed", s.monitorIDs[0] == kept && s.advice == nil && s.phase == .running)
            }
            CGWarpMouseCursorPosition(CGPoint(x: CGDisplayBounds(before.main).midX, y: CGDisplayBounds(before.main).midY))
            await s.stopAndWait()
            print("     stop: \(s.stopTimes)")
            try? await Task.sleep(for: .seconds(1))
            check("round \(round): displays exactly as before", Displays.snapshot() == before)
        }
        exit(1)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !quitting else { return .terminateNow }
        quitting = true
        // Never hang a logout: process exit undoes the displays anyway. Whichever ends first quits.
        Task { await model.quit(); sender.reply(toApplicationShouldTerminate: true) }
        // Off the main thread, so that it holds even if that thread is stuck.
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { _exit(1) }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Draws the interface without showing a window, to review it on a Mac someone is using.
    private func drawInterface(to folder: URL) throws {
        guard let model else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func draw(_ view: some View, _ size: NSSize, _ name: String) throws {
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
        }
        let size = NSSize(width: 1040, height: 720)
        for l in model.layouts {
            model.selectLayout(l.id)
            try draw(MainView(model: model), size, "layout-\(l.name.lowercased())")
        }
        model.selectLayout(MonitorLayout.presets[1].id)
        let c = model.session.compositor, target = c.makeOffscreenTarget(optics: .xreal1S)!, b = c.queue.makeCommandBuffer()!
        model.session.scene.turnRehearsal(yaw: 14, pitch: 4)
        c.setNote(NoteCard.make(title: "Checkout redesign is waiting for you", detail: "MacBook Pro", isUrgent: true))
        let f = model.session.scene.frame(at: CACurrentMediaTime())
        c.encode(into: target, buffer: b, panels: f.panels, head: f.head, optics: f.optics, highlighted: f.highlighted, noteOpacity: 1)
        b.commit()
        b.waitUntilCompleted()
        try draw(MainView(model: model, still: Compositor.image(from: target), showsPreview: true), size, "preview")
        try draw(MainView(model: model), NSSize(width: 880, height: 620), "layout-smallest")
        try draw(SettingsView(model: model), NSSize(width: 560, height: 520), "settings")
    }
}
