import AppKit
import HorizonCore
import HorizonRender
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let i = CommandLine.arguments.firstIndex(of: "--render-ui"), i + 1 < CommandLine.arguments.count {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.windows.forEach { $0.orderOut(nil) }
            do { try drawInterface(to: URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)) } catch { print(error); exit(1) }
            exit(0)
        }
        model?.start(at: true)
        // Ctrl-C, kill and logout all go through the same orderly stop.
        for s in [SIGINT, SIGTERM, SIGHUP] {
            signal(s, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: s, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !quitting else { return .terminateNow }
        quitting = true
        Task {
            // Never hang a logout: process exit undoes the displays anyway.
            await withTaskGroup(of: Void.self) { g in
                g.addTask { await model.quit() }
                g.addTask { try? await Task.sleep(for: .seconds(8)) }
                await g.next()
                g.cancelAll()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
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
        model.selectLayout(Layout.presets[1].id)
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
