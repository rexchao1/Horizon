import CoreGraphics
import HorizonCore
import HorizonSystem
import QuartzCore

// In the app these names, written as always, go through `Displays` and `Clock`, so that the robot (docs/robot.md) can run whole sessions
// without touching this Mac. Without a stand-in, which only tests set, they are macOS's own.
func CGDisplayBounds(_ id: CGDirectDisplayID) -> CGRect { Displays.bounds(id) }
func CGDisplayMirrorsDisplay(_ id: CGDirectDisplayID) -> CGDirectDisplayID { Displays.mirrors(id) }
func CGDisplayIsBuiltin(_ id: CGDirectDisplayID) -> boolean_t { Displays.isBuiltIn(id) }
func CGMainDisplayID() -> CGDirectDisplayID { Displays.main }
@discardableResult func CGWarpMouseCursorPosition(_ p: CGPoint) -> CGError { Displays.warpPointer(p) }
@discardableResult func CGAssociateMouseAndMouseCursorPosition(_ on: boolean_t) -> CGError { Displays.freePointer(on) }
func CACurrentMediaTime() -> CFTimeInterval { Clock.standIn?.now ?? QuartzCore.CACurrentMediaTime() }
/// Nothing may reach other apps, the keyboard or a real screen.
var isStandIn: Bool { Displays.standIn != nil }
