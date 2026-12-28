import Foundation
import HorizonGlasses

// Arguments: port, guardian path. Takes the buttons over on 127.0.0.1 and waits to be killed.
let arguments = CommandLine.arguments
let control = GlassesControl(endpoint: .init(host: "127.0.0.1", port: UInt16(arguments[1])!), guardian: URL(fileURLWithPath: arguments[2]))
control.start()
control.takeOverButtons()
Thread.sleep(forTimeInterval: 60)
