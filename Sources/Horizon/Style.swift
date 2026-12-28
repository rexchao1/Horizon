import SwiftUI

/// Horizon's look: the minutes after sunset. Deep blue above, one warm line of light, quiet panes.
/// The warm colour always means "here": what is chosen, what is looked at, or the one thing to press.
enum Dusk {
    static let zenith = Color(red: 0.035, green: 0.043, blue: 0.090)
    static let sky = Color(red: 0.090, green: 0.102, blue: 0.205)
    static let glow = Color(red: 0.290, green: 0.200, blue: 0.300)
    static let light = Color(red: 1.0, green: 0.800, blue: 0.580)
    static let ground = Color(red: 0.028, green: 0.032, blue: 0.062)
    static let text = Color(red: 0.950, green: 0.950, blue: 0.970)
    static let soft = Color(red: 0.720, green: 0.740, blue: 0.840)
    static let pane = Color(red: 0.330, green: 0.370, blue: 0.590)
    /// Text on the warm colour.
    static let ink = Color(red: 0.16, green: 0.09, blue: 0.05)
    /// What controls sit on, and the line around it.
    static let shelf = Color(red: 0.070, green: 0.080, blue: 0.150)
    static let line = Color.white.opacity(0.10)
}

/// Four sizes, and no others.
extension Font {
    static let title = Font.system(size: 20, weight: .semibold)
    static let heading = Font.system(size: 13, weight: .semibold)
    static let label = Font.system(size: 13)
    static let detail = Font.system(size: 12)
}

extension Animation {
    /// One movement for everything that changes place.
    static let settle = Animation.spring(response: 0.38, dampingFraction: 0.86)
}

struct SkyBackground: View {
    /// Where the horizon sits, from the top.
    var horizon: CGFloat
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .top) {
                Dusk.ground
                LinearGradient(stops: [.init(color: Dusk.zenith, location: 0), .init(color: Dusk.sky, location: 0.62), .init(color: Dusk.glow, location: 1)],
                               startPoint: .top, endPoint: .bottom).frame(height: max(0, horizon))
                // The last light on the ground.
                LinearGradient(colors: [Dusk.glow.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 70).offset(y: horizon)
                RadialGradient(colors: [Dusk.light.opacity(0.20), .clear], center: .center, startRadius: 0, endRadius: g.size.width * 0.42)
                    .frame(width: g.size.width, height: g.size.width * 0.84).scaleEffect(x: 1, y: 0.16).offset(y: horizon - g.size.width * 0.42)
                Rectangle().fill(LinearGradient(colors: [.clear, Dusk.light.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 1).offset(y: horizon)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .top)
            .clipped()
        }
        .accessibilityHidden(true)
    }
}

// MARK: Buttons

/// The one important button.
struct LightButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var fills = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold)).foregroundStyle(Dusk.ink).lineLimit(1)
            .padding(.horizontal, 20).frame(maxWidth: fills ? .infinity : nil).frame(height: 34)
            .background(Dusk.light.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.6), in: .rect(cornerRadius: 9))
            .contentShape(.rect(cornerRadius: 9))
    }
}

/// Every other button.
struct QuietButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isOver = false
    var isOn = false
    var fills = false
    var height: CGFloat = 34
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).lineLimit(1)
            .foregroundStyle(isOn ? Dusk.ink : isEnabled ? Dusk.text : Dusk.soft)
            .padding(.horizontal, fills ? 6 : 12).frame(maxWidth: fills ? .infinity : nil).frame(height: height)
            .background(isOn ? AnyShapeStyle(Dusk.light) : AnyShapeStyle(Dusk.pane.opacity(configuration.isPressed ? 0.62 : isOver && isEnabled ? 0.48 : 0.32)), in: .rect(cornerRadius: 9))
            .opacity(isEnabled ? 1 : 0.7)
            .contentShape(.rect(cornerRadius: 9))
            .onHover { isOver = $0 }
    }
}

// MARK: Controls

extension View {
    /// Shows which control the keyboard moves.
    func ring(_ isOn: Bool, _ radius: CGFloat) -> some View {
        overlay(RoundedRectangle(cornerRadius: radius + 3).strokeBorder(Dusk.light, lineWidth: 2).padding(-3).opacity(isOn ? 1 : 0)).focusEffectDisabled()
    }
    /// A group of controls on the sky.
    func shelf(_ radius: CGFloat = 14) -> some View {
        background(Dusk.shelf.opacity(0.86), in: .rect(cornerRadius: radius)).overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Dusk.line))
    }
}

/// A slider thick enough to hit without aiming. Drag anywhere on it, or use the arrow keys.
struct DuskSlider: View {
    let name: String
    let value: Double
    let range: ClosedRange<Double>
    /// How far an arrow key goes. With `isStepped` nothing lies between.
    var step: Double
    var isStepped = false
    /// Marked, and caught gently when dragging past it.
    var mark: Double?
    var spoken: String
    /// Drawn instead of a filled part, for a scale without an empty end.
    var tones: [Color]?
    var set: (Double) -> Void
    var ended: () -> Void = {}

    @FocusState private var isFocused: Bool
    @State private var isOver = false
    @Environment(\.isEnabled) private var isEnabled
    private let height: CGFloat = 20

    private func fraction(_ v: Double) -> CGFloat { CGFloat((min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound)) }

    var body: some View {
        GeometryReader { g in
            let room = g.size.width - height, x = fraction(value) * room
            ZStack(alignment: .leading) {
                if let tones { Capsule().fill(LinearGradient(colors: tones, startPoint: .leading, endPoint: .trailing)).opacity(isEnabled ? 0.85 : 0.3) } else {
                    Capsule().fill(Dusk.pane.opacity(isOver && isEnabled ? 0.44 : 0.34))
                    if isEnabled { Capsule().fill(Dusk.soft.opacity(0.62)).frame(width: x + height) }
                }
                if let mark { Capsule().fill(Dusk.text.opacity(0.7)).frame(width: 2, height: 8).offset(x: fraction(mark) * room + height / 2 - 1) }
                // Dimmed means not known, so it points at nothing.
                if isEnabled { Circle().fill(Color.white).padding(2).shadow(color: .black.opacity(0.35), radius: 2, y: 1).frame(width: height).offset(x: x) }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                var v = range.lowerBound + Double(min(max((d.location.x - height / 2) / room, 0), 1)) * (range.upperBound - range.lowerBound)
                if isStepped { v = (v / step).rounded() * step }
                if let mark, abs(fraction(v) - fraction(mark)) * room < 5 { v = mark }
                if v != value { set(v) }
            }.onEnded { _ in ended() })
        }
        .frame(height: height)
        .onHover { isOver = $0 }
        .focusable(isEnabled).focused($isFocused)
        .ring(isFocused, height / 2)
        .onMoveCommand { d in
            switch d {
            case .left, .down: move(-1)
            case .right, .up: move(1)
            @unknown default: break
            }
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { if $0 != value { set($0); ended() } }), in: range, step: step) { Text(name) }.accessibilityValue(spoken).disabled(!isEnabled)
        }
    }

    private func move(_ by: Double) {
        let v = min(max(value + by * step, range.lowerBound), range.upperBound)
        if v != value { set(v); ended() }
    }
}

/// One of a few, all in sight.
struct DuskChoice<Value: Hashable>: View {
    struct Option: Identifiable { var id: Value, name: String, symbol: String? = nil }
    let name: String
    let options: [Option]
    let value: Value?
    var set: (Value) -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { o in
                let isOn = o.id == value
                Button { set(o.id) } label: {
                    VStack(spacing: 3) {
                        if let s = o.symbol { Image(systemName: s).font(.system(size: 14)).frame(height: 16) }
                        Text(o.name).font(.detail).lineLimit(1).truncationMode(.tail)
                    }
                    .foregroundStyle(isOn ? Dusk.text : Dusk.soft)
                    .padding(.horizontal, 1)
                    .frame(maxWidth: .infinity).frame(height: o.symbol == nil ? 26 : 44)
                    .background(Dusk.pane.opacity(isOn ? (isEnabled ? 0.85 : 0.3) : 0), in: .rect(cornerRadius: 7))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).help(o.name)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Dusk.pane.opacity(0.20), in: .rect(cornerRadius: 9))
        .accessibilityElement(children: .contain).accessibilityLabel(name)
    }
}

/// A switch with its words, so that all of it can be clicked.
struct DuskSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .center, spacing: 10) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                Capsule().fill(configuration.isOn ? AnyShapeStyle(Dusk.light) : AnyShapeStyle(Dusk.pane.opacity(0.5)))
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) { Circle().fill(.white).padding(2).shadow(color: .black.opacity(0.35), radius: 1.5, y: 1) }
                    .animation(.easeOut(duration: 0.15), value: configuration.isOn)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
