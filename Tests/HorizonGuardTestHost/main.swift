import AppKit
import HorizonGuard

// Horizon's stand-in, for tests to hang and kill. Arguments: guardian, folder for the log, and what goes wrong: "obeys", "slow" (begins to stop and
// never ends), "hangs" (its main thread, once the guardian is ready), "dies". No shortcut is taken; a test sends the guardian SIGUSR1 instead.
setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments, way = arguments[3]
let log = EventLog(directory: URL(fileURLWithPath: arguments[2], isDirectory: true), by: "app", version: "1.2.3")
log.note("start")
nonisolated(unsafe) var escape: EscapeGuard!
var calls = EscapeGuard.Calls()
calls.ready = { print("ready \($0)"); DispatchQueue.main.async {
    if way == "hangs" { Thread.sleep(forTimeInterval: 60) }
    if way == "dies" { _exit(1) }
} }
calls.stop = {
    print("asked to stop")
    if way == "obeys" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { escape.over(); log.note("over"); log.flush(); print("over") } }
}
calls.force = { print("force \($0.map { "\($0)" } ?? "?")") }
calls.lost = { print("lost") }
escape = EscapeGuard(executable: URL(fileURLWithPath: arguments[1]), log: log, version: "1.2.3", keys: [], calls: calls)
escape.start()
let watch = StallWatch(onStuck: { log.note("main thread stuck") }, onBack: { log.note("main thread back", ["seconds": .init($0)]) }, onBeat: { escape.beat() })
DispatchQueue.global().asyncAfter(deadline: .now() + 40) { _exit(9) }
RunLoop.main.run()
