import Foundation
import HorizonGlasses

// Arguments: port, guardian path, then settings to borrow as ID=VALUE. Without any it takes the buttons over.
// On 127.0.0.1 only. Waits to be killed; "set ID=VALUE" on standard input is the user changing something.
let arguments = CommandLine.arguments
let control = GlassesControl(endpoint: .init(host: "127.0.0.1", port: UInt16(arguments[1])!), guardian: URL(fileURLWithPath: arguments[2]))
func pair(_ text: String) -> (ControlWire.Setting, Int) {
    let p = text.split(separator: "=")
    return (ControlWire.Setting(rawValue: UInt16(p[0])!)!, Int(p[1])!)
}
control.start()
if arguments.count == 3 { control.takeOverButtons() }
for a in arguments.dropFirst(3) { let (s, v) = pair(a); control.borrow(s, to: v) }
Thread { while let line = readLine() { let (s, v) = pair(String(line.dropFirst(4))); control.set(s, to: v) } }.start()
Thread.sleep(forTimeInterval: 60)
