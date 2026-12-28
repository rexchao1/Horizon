import SwiftUI

/// Horizon's look: the minutes after sunset. Deep blue above, one warm line of light, quiet panes.
/// The warm colour always means "here": the monitor being looked at, or the one thing to press.
enum Dusk {
    static let zenith = Color(red: 0.035, green: 0.043, blue: 0.090)
    static let sky = Color(red: 0.090, green: 0.102, blue: 0.205)
    static let glow = Color(red: 0.260, green: 0.190, blue: 0.290)
    static let light = Color(red: 1.0, green: 0.800, blue: 0.580)
    static let ground = Color(red: 0.028, green: 0.032, blue: 0.062)
    static let text = Color(red: 0.950, green: 0.950, blue: 0.970)
    static let soft = Color(red: 0.690, green: 0.710, blue: 0.810)
    static let pane = Color(red: 0.330, green: 0.370, blue: 0.590)
}

struct SkyBackground: View {
    /// Where the horizon sits, from the top.
    var horizon: CGFloat
    var body: some View {
        GeometryReader { g in
            let y = g.size.height * horizon
            ZStack(alignment: .top) {
                LinearGradient(stops: [.init(color: Dusk.zenith, location: 0), .init(color: Dusk.sky, location: 0.62), .init(color: Dusk.glow, location: 1)],
                               startPoint: .top, endPoint: .bottom).frame(height: y)
                LinearGradient(colors: [Dusk.ground.opacity(0.4), Dusk.ground], startPoint: .top, endPoint: .bottom)
                    .background(Dusk.ground).frame(height: g.size.height - y).offset(y: y)
                Rectangle().fill(LinearGradient(colors: [.clear, Dusk.light.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 1).offset(y: y)
                    .shadow(color: Dusk.light.opacity(0.7), radius: 14)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The one important button.
struct LightButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(red: 0.16, green: 0.09, blue: 0.05))
            .padding(.horizontal, 22).frame(height: 36)
            .background(Dusk.light.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4), in: .rect(cornerRadius: 10))
            .contentShape(.rect(cornerRadius: 10))
    }
}
