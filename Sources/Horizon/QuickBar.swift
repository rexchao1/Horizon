import AppKit
import HorizonSystem
import SwiftUI

/// Round buttons at the top of a monitor. Pressing one with a value opens its slider below.
struct QuickBarView: View {
    let model: AppModel
    /// All that is changed here is for `model.selected`, whichever monitor the bar itself hangs on.
    @Binding var open: QuickControl?
    /// Where the pointer is in this view. SwiftUI's own hovering counts on an app in front, which Horizon is not here.
    var pointer: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = CGSize(width: 520, height: 200)

    var body: some View {
        let look = model.look
        VStack(spacing: 10) {
            if model.layout.placements.count > 1 {
                MonitorChoice(model: model, size: CGSize(width: 56, height: 30), pointer: pointer).disabled(look.heldBecause != nil)
            }
            HStack(spacing: 4) {
                ForEach(QuickControl.allCases) { c in button(c).disabled(look.heldBecause != nil && !c.worksWhenHeld) }
            }
            if let c = open {
                HStack(spacing: 12) {
                    QuickSlider(model: model, control: c)
                    Text(model.words(c)).font(.label.monospacedDigit()).lineLimit(1).fixedSize().frame(width: 74, alignment: .trailing).accessibilityHidden(true)
                }
                .padding(.horizontal, 8).padding(.bottom, 2)
            } else if let why = look.heldBecause {
                Text(why).font(.detail).foregroundStyle(Dusk.soft).padding(.bottom, 2)
            }
        }
        .padding(10).frame(width: Self.size.width)
        .background(Dusk.shelf, in: .rect(cornerRadius: 22)).overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Dusk.line))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: open)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .coordinateSpace(.named("bar"))
        .foregroundStyle(Dusk.text).tint(Dusk.light).environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain).accessibilityLabel("Quick bar")
    }

    private func button(_ c: QuickControl) -> some View {
        let said = c == .tidy ? model.tidying : nil
        return RoundButton(title: said?.title ?? c.title, symbol: said == nil ? c.symbol : "checkmark", help: c.help, words: c.hasValue ? model.words(c) : "", isOpen: open == c, pointer: pointer) {
            if c.hasValue { open = open == c ? nil : c } else { model.press(c) }
        }
        .disabled(c == .tidy && model.layout.placements.count < 2)
    }
}

private struct RoundButton: View {
    let title: String, symbol: String, help: String
    let words: String
    var isOpen: Bool
    var pointer: CGPoint?
    var act: () -> Void
    @State private var place = CGRect.zero
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let isOver = isEnabled && pointer.map(place.contains) ?? false
        Button(action: act) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(isOpen ? Dusk.ink : Dusk.text)
                    .frame(width: 42, height: 42)
                    .background(isOpen ? AnyShapeStyle(Dusk.light) : AnyShapeStyle(Dusk.pane.opacity(isOver ? 0.7 : 0.36)), in: .circle)
                Text(title).font(.detail).foregroundStyle(isOpen || isOver ? Dusk.text : Dusk.soft).lineLimit(1).fixedSize()
            }
            .frame(width: 68).contentShape(.rect).opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("bar")) } action: { place = $0 }
        .help(help)
        .accessibilityLabel(title).accessibilityValue(words)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

/// Puts the bar on a virtual monitor as an ordinary panel, so it is seen in the glasses and the usual pointer works on it.
@MainActor @Observable
final class QuickBar {
    private(set) var slot: Int?
    var open: QuickControl? { didSet { touch() } }
    fileprivate(set) var pointer: CGPoint?
    var isOpen: Bool { slot != nil }
    /// Without use it goes after this.
    static let patience = 5.0

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var panel: BarPanel?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var used = 0.0
    @ObservationIgnored private var lastPointer = CGPoint.zero
    /// Escape is taken from the other apps only while the bar is there.
    @ObservationIgnored var onOpen: ((Bool) -> Void)?

    func attach(_ m: AppModel) { model = m }
    /// Something was done with it.
    func touch() { used = CACurrentMediaTime() }

    func show(on slot: Int) {
        guard let model, model.session.monitorIDs[slot] != nil else { return }
        let isNew = panel == nil
        self.slot = slot
        touch()
        let p = panel ?? BarPanel(NSHostingViewForBar(rootView: AnyView(BarRoot(model: model, bar: self)), bar: self))
        panel = p
        place()
        guard isNew else { return }
        let isCalm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        p.alphaValue = isCalm ? 1 : 0
        p.orderFrontRegardless()
        if !isCalm { NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 } }
        onOpen?(true)
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func close() {
        guard isOpen else { return }
        // Let go in the middle of a drag: what was set counts.
        if let c = open, NSEvent.pressedMouseButtons != 0 { model?.settle(c) }
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        (slot, open, pointer) = (nil, nil, nil)
        onOpen?(false)
    }

    private func place() {
        guard let slot, let panel, let id = model?.session.monitorIDs[slot] else { return }
        let b = CGDisplayBounds(id), size = QuickBarView.size
        let menu = Displays.screen(for: id).map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 32
        let f = NSRect(x: (b.midX - size.width / 2).rounded(), y: CGDisplayBounds(CGMainDisplayID()).height - b.minY - menu - 12 - size.height, width: size.width, height: size.height)
        if f != panel.frame { panel.setFrame(f, display: true) }
    }

    private func look() {
        guard let model, let slot, let panel, model.session.phase == .running, !model.isPaused, model.session.monitorIDs[slot] != nil else { return close() }
        // The monitor may have been moved among the Mac's displays.
        place()
        let p = NSEvent.mouseLocation, isOver = panel.frame.insetBy(dx: -30, dy: -30).contains(p)
        if isOver, p != lastPointer || NSEvent.pressedMouseButtons != 0 { touch() }
        lastPointer = p
        // Who listens to it needs longer.
        if CACurrentMediaTime() - used > Self.patience, !NSWorkspace.shared.isVoiceOverEnabled { close() }
    }
}

private struct BarRoot: View {
    let model: AppModel
    @Bindable var bar: QuickBar
    var body: some View { QuickBarView(model: model, open: $bar.open, pointer: bar.pointer) }
}

/// Never takes the keyboard from the app being used, nor brings Horizon to the front.
final class BarPanel: NSPanel {
    init(_ view: NSView) {
        super.init(contentRect: NSRect(origin: .zero, size: QuickBarView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Quick bar"
        // Above the menu bar's level, so also over a full-screen app.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        appearance = NSAppearance(named: .darkAqua)
        contentView = view
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Hears the pointer and the first click although Horizon is not the app in front.
private final class NSHostingViewForBar: NSHostingView<AnyView> {
    private weak var bar: QuickBar?
    init(rootView: AnyView, bar: QuickBar) { self.bar = bar; super.init(rootView: rootView); sizingOptions = [] }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @available(*, unavailable) required init(rootView: AnyView) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas where a.owner === self && a.options.contains(.activeAlways) && a.userInfo?["bar"] != nil { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: ["bar": true]))
    }
    private func follow(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        bar?.pointer = isFlipped ? p : CGPoint(x: p.x, y: bounds.height - p.y)
    }
    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); follow(event) }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); follow(event) }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); bar?.pointer = nil }
}
