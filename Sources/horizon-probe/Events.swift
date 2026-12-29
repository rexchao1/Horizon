import Foundation
import HorizonGuard

/// Horizon's own log, `EventLog`.
func events() {
    let folder = option("dir").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? eventDirectory(data: horizonDataDirectory())
    let log = EventReader(folder)
    guard !log.events.isEmpty else { return print("Nothing in \(folder.path(percentEncoded: false)). Horizon writes there from its first start on.") }
    func show(_ e: [EventReader.Event]) { print(flag("json") ? e.map(\.raw).joined(separator: "\n") : EventReader.text(e)) }
    if arguments.contains("all") { return show(log.events) }
    if arguments.contains("marks") {
        let marks = log.marks()
        if marks.isEmpty { print("Nobody has marked anything.") }
        for m in marks { show(m); print("") }
        return
    }
    let sessions = log.sessions
    guard let last = sessions.last else { print("No session yet, only:"); return show(log.events) }
    show(last)
    if !flag("json") { print("\n\(sessions.count) sessions, \(log.marks().count) marks in \(folder.path(percentEncoded: false))") }
}
