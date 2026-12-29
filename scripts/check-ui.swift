// Uses the running app like a person: real mouse and keyboard events, read back through Accessibility. See scripts/check-ui.sh.
// Stops at once when the pointer moves by itself (someone is back), or when an event would reach another app.
import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import ScreenCaptureKit

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
if arguments.count == 4 { bystanders(arguments[1], arguments[2]) }
let pid = pid_t(arguments[1])!, simulatorLog = arguments[2], dataFolder = arguments[3], pictures = arguments[4]
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 3)
var failures = 0

func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    print("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : ": \(detail())")")
    if !ok { failures += 1; shot("fail-\(failures)") }
}
func stop(_ why: String) -> Never { print("STOPPED \(why)"); exit(3) }
func pause(_ seconds: Double) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
func until(_ seconds: Double = 2, _ done: () -> Bool) -> Bool {
    let end = Date(timeIntervalSinceNow: seconds)
    while Date() < end { if done() { return true }; pause(0.02) }
    return done()
}

// MARK: Reading

struct Element: Equatable {
    let e: AXUIElement
    func read<T>(_ a: String) -> T? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v as? T : nil }
    var role: String { read(kAXRoleAttribute) ?? "" }
    var name: String {
        for a in [kAXDescriptionAttribute, kAXTitleAttribute] { if let s: String = read(a), !s.isEmpty { return s } }
        return role == "AXStaticText" ? value : ""
    }
    var value: String { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, kAXValueAttribute as CFString, &v) == .success ? v.map { "\($0)" } ?? "" : "" }
    var isEnabled: Bool { read(kAXEnabledAttribute) ?? true }
    var isSelected: Bool { read(kAXSelectedAttribute) ?? false }
    var isFocused: Bool { read(kAXFocusedAttribute) ?? false }
    var children: [Element] { ((read(kAXChildrenAttribute) as [AXUIElement]?) ?? []).map(Element.init) }
    var frame: CGRect {
        var p = CGPoint.zero, s = CGSize.zero, v: CFTypeRef?
        if AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &v) == .success { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &v) == .success { AXValueGetValue(v as! AXValue, .cgSize, &s) }
        return CGRect(origin: p, size: s)
    }
    var centre: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    func all(_ depth: Int = 0) -> [Element] { depth > 40 ? [] : [self] + children.flatMap { $0.all(depth + 1) } }
    func dump(_ indent: Int = 0) {
        let f = frame
        print(String(repeating: "  ", count: indent) + "\(role) '\(name)' = \(value.prefix(60)) [\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))]\(isEnabled ? "" : " off")\(isSelected ? " selected" : "")\(isFocused ? " focused" : "")")
        children.forEach { $0.dump(indent + 1) }
    }
}
var windows: [Element] { ((Element(e: app).read(kAXWindowsAttribute) as [AXUIElement]?) ?? []).map(Element.init) }
var mainWindow: Element? { windows.first { ($0.read(kAXTitleAttribute) as String?) == "Horizon" } }
func find(_ name: String, role: String? = nil, in root: Element? = nil) -> Element? {
    let everything = (root ?? mainWindow)?.all() ?? []
    return everything.first { $0.name == name && (role == nil || $0.role == role) } ?? everything.first { $0.name.hasPrefix(name) && (role == nil || $0.role == role) }
}
func need(_ name: String, role: String? = nil, in root: Element? = nil) -> Element {
    var found: Element?
    _ = until(2) { found = find(name, role: role, in: root); return found != nil }
    guard let found else { shot("missing"); (root ?? mainWindow)?.dump(); stop("'\(name)' is not there") }
    return found
}

/// What the app wrote down, which is what counts.
struct Monitor: Decodable, Equatable { var slot: Int, yaw, pitch, distance, width: Double, resolution: String, shape: String, curve: Double?, lean: Double? }
struct Layout: Decodable { var id: UUID, name: String, placements: [Monitor] }
struct Saved: Decodable { var selected: UUID, layouts: [Layout] }
func saved() -> Saved? { (try? Data(contentsOf: URL(fileURLWithPath: dataFolder + "/layouts.json"))).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } }
func written() -> String { (try? String(contentsOfFile: simulatorLog, encoding: .utf8)) ?? "" }

// MARK: Acting

let source = CGEventSource(stateID: .hidSystemState)
var pointer = CGEvent(source: nil)!.location
func still() {
    if NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier == pid })?.isTerminated ?? true { stop("Horizon is gone") }
    if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] != nil { stop("the screen is locked") }
    let now = CGEvent(source: nil)!.location
    if hypot(now.x - pointer.x, now.y - pointer.y) > 3 { stop("someone moved the pointer: \(pointer) to \(now)") }
}
/// macOS lets an app started from a terminal only ask to be in front.
func front() {
    // Asked again, because an app that is still starting does not always hear it.
    let isThere = until(8) {
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        mainWindow.map { _ = AXUIElementPerformAction($0.e, kAXRaiseAction as CFString) }
        pause(0.3)
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    if !isThere { stop("Horizon does not come to the front; \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing") is, \(windows.count) windows") }
    pause(0.4)
}
func isOurs(_ p: CGPoint) -> Bool {
    var e: AXUIElement?, owner: pid_t = 0
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &e) == .success, let e else { return false }
    AXUIElementGetPid(e, &owner)
    return owner == pid
}
func mouse(_ type: CGEventType, _ p: CGPoint, flags: CGEventFlags = [], clicks: Int64 = 1) {
    let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: type == .rightMouseDown || type == .rightMouseUp ? .right : .left)!
    e.flags = flags
    e.setIntegerValueField(.mouseEventClickState, value: clicks)
    e.post(tap: .cghidEventTap)
    pointer = p
}
func move(_ p: CGPoint) { still(); mouse(.mouseMoved, p); pause(0.08) }
func click(_ p: CGPoint) {
    move(p)
    guard isOurs(p) else { shot("not-ours"); stop("\(p) is not Horizon's") }
    mouse(.leftMouseDown, p); pause(0.04); mouse(.leftMouseUp, p); pause(0.15)
}
func click(_ e: Element) { click(e.centre) }
/// At 120 events a second, as a good mouse. `hold` is called with the button still down.
func drag(_ a: CGPoint, _ b: CGPoint, seconds: Double = 0.5, flags: CGEventFlags = [], hold: () -> Void = {}) {
    move(a)
    guard isOurs(a) else { shot("not-ours"); stop("\(a) is not Horizon's") }
    mouse(.leftMouseDown, a, flags: flags); pause(0.05)
    let steps = max(2, Int(seconds * 120)), began = Date()
    for i in 1...steps {
        let t = Double(i) / Double(steps)
        mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), flags: flags)
        pause(max(0.001, began.timeIntervalSinceNow + seconds * t))
    }
    pause(0.05); hold()
    mouse(.leftMouseUp, b, flags: flags); pause(0.25)
}
let keys: [String: CGKeyCode] = ["left": 123, "right": 124, "down": 125, "up": 126, "tab": 48, "space": 49, "return": 36, "escape": 53, "delete": 51, "z": 6, "n": 45, "w": 13, "q": 12, "p": 35, "r": 15, "b": 11,
                                 ",": 43, ".": 47, "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "h": 4, "a": 0]
func key(_ k: String, _ flags: CGEventFlags = [], anywhere: Bool = false) {
    still()
    if !anywhere, NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { shot("not-front"); stop("another app is in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")") }
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: source, virtualKey: keys[k]!, keyDown: down)!
        e.flags = flags
        e.post(tap: .cghidEventTap)
        pause(0.03)
    }
    pause(0.12)
}
func type(_ text: String) {
    for c in text {
        still()
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)!
            let u = Array(String(c).utf16)
            e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
            e.postToPid(pid)
        }
        pause(0.03)
    }
}
func shot(_ name: String, of id: CGWindowID? = nil) {
    guard let id = id ?? windowIDs().first else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l\(id)", "\(pictures)/\(name).png"]
    try? p.run(); p.waitUntilExit()
}
/// Front to back. The glasses' picture is on a level of its own and left out.
func windowIDs() -> [CGWindowID] {
    ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [])
        .filter { ($0["kCGWindowOwnerPID"] as? pid_t) == pid && ($0["kCGWindowLayer"] as? Int ?? 0) < 1000 && (($0["kCGWindowBounds"] as? [String: Double])?["Height"] ?? 0) > 60 }
        .compactMap { $0["kCGWindowNumber"] as? CGWindowID }
}

// MARK: What belongs to others

func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain) }
func output() -> AudioObjectID {
    var a = address(kAudioHardwarePropertyDefaultOutputDevice), d = AudioObjectID(0), size = UInt32(4)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &d)
    return d
}
func setOutput(_ d: AudioObjectID) { var a = address(kAudioHardwarePropertyDefaultOutputDevice), d = d; AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, 4, &d) }
func volume(of d: AudioObjectID) -> Float32 {
    var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput), v = Float32(-1), size = UInt32(4)
    AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v)
    return v
}
func setVolume(of d: AudioObjectID, _ v: Float32) { var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput), v = v; if v >= 0 { AudioObjectSetPropertyData(d, &a, 0, nil, 4, &v) } }

/// "remember FILE x" writes down the pointer, the app in front, the sound and everyone's windows; "restore FILE x" puts the first three back
/// and says which windows of others ended up elsewhere.
func bystanders(_ what: String, _ file: String) -> Never {
    struct Before: Codable { var pointer: CGPoint, front: pid_t, output: AudioObjectID, volume: Float32, windows: [String: CGRect] }
    func now() -> Before {
        var places: [String: CGRect] = [:]
        for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [] where w["kCGWindowLayer"] as? Int == 0 {
            if let b = w["kCGWindowBounds"], let r = CGRect(dictionaryRepresentation: b as! CFDictionary) { places["\(w["kCGWindowOwnerName"] ?? "?") \(w["kCGWindowNumber"] ?? 0)"] = r }
        }
        return Before(pointer: CGEvent(source: nil)!.location, front: NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0, output: output(), volume: volume(of: output()), windows: places)
    }
    if what == "remember" { try! JSONEncoder().encode(now()).write(to: URL(fileURLWithPath: file)); exit(0) }
    let old = try! JSONDecoder().decode(Before.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
    let then = now()
    if then.output != old.output || abs(then.volume - old.volume) > 0.004 {
        print("sound put back by the script: \(then.output) at \(then.volume), was \(old.output) at \(old.volume)")
        setOutput(old.output); setVolume(of: old.output, old.volume)
    }
    CGWarpMouseCursorPosition(old.pointer)
    NSRunningApplication(processIdentifier: old.front)?.activate()
    for (name, r) in old.windows where then.windows[name] != nil && then.windows[name] != r { print("MOVED \(name): \(r) to \(then.windows[name]!)") }
    exit(0)
}

// MARK: What is tried

func monitors(in root: Element? = nil) -> [Int: CGRect] {
    var all: [Int: CGRect] = [:]
    for e in find("Your monitors around you", in: root)?.children ?? [] { if e.name.hasPrefix("Monitor "), let n = Int(e.name.dropFirst(8)) { all[n] = e.frame } }
    return all
}
/// In the map, not the number that chooses it.
func monitor(_ n: Int, in root: Element? = nil) -> Element { need("Monitor \(n)", role: "AXButton", in: need("Your monitors around you", in: root)) }
func place(_ n: Int) -> Monitor? { saved().flatMap { s in s.layouts.first { $0.id == s.selected } }?.placements.first { $0.slot == n - 1 } }
func layout(_ name: String) { click(need(name + ",", role: "AXButton")); pause(0.45) }
/// A built-in layout as it came, whatever was done to it before.
func fresh(_ name: String) { layout(name); if let b = find("Put back") { click(b); pause(0.45) } }
func chosen() -> Int { monitors().keys.first { monitor($0).isSelected } ?? 0 }
func near(_ a: Double, _ b: Double, _ by: Double = 0.02) -> Bool { abs(a - b) <= by }
let gallery = [("One", 1), ("Two", 2), ("Stacked", 2), ("Three", 3), ("Three + top", 4), ("Four", 4), ("Main + two", 3), ("Ultrawide", 1)]

/// The newest value the simulated glasses were given, by the number of the message.
func setting(_ n: Int) -> Int? { written().split(separator: "\n").last { $0.hasPrefix("setting \(n) = ") }.flatMap { Int($0.split(separator: " ").last!) } }
/// Where a slider stands.
func level(_ name: String, in root: Element? = nil) -> Double { Double(need(name, role: "AXSlider", in: root).value) ?? -1 }
func slide(_ e: Element, _ from: Double, _ to: Double, seconds: Double = 0.4) {
    let f = e.frame, room = f.width - 20
    drag(CGPoint(x: f.minX + 10 + room * from, y: f.midY), CGPoint(x: f.minX + 10 + room * to, y: f.midY), seconds: seconds)
}
func says(_ text: String) -> Bool { mainWindow?.all().contains { $0.role == "AXStaticText" && $0.value.hasPrefix(text) } ?? false }
func displays() -> String {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32), n: UInt32 = 0
    CGGetOnlineDisplayList(32, &ids, &n)
    return ids.prefix(Int(n)).sorted().map { "\($0) \(CGDisplayBounds($0)) \(CGDisplayPixelsWide($0)) \(CGMainDisplayID() == $0)" }.joined(separator: "; ")
}
func count() -> Int { var n: UInt32 = 0; CGGetOnlineDisplayList(0, nil, &n); return Int(n) }
func panel() -> Element? { windows.first { $0.all().contains { $0.name == "Open Horizon" } } }
func openPanel() -> Element {
    guard let bar = Element(e: app).read("AXExtrasMenuBar") as AXUIElement?, let item = Element(e: bar).children.first else { stop("no menu bar item") }
    click(item.centre); pause(0.6)
    guard let p = panel() else { shot("no-panel"); stop("the panel did not open") }
    return p
}
func resizeWindow(to s: CGSize) {
    let f = mainWindow!.frame
    drag(CGPoint(x: f.maxX - 2, y: f.maxY - 2), CGPoint(x: f.minX + s.width - 2, y: f.minY + s.height - 2)); pause(0.4)
}

/// Films a display or a window: when each new picture came, how bright it was, and where the leftmost bright edge stood.
final class Film: NSObject, SCStreamOutput, @unchecked Sendable {
    struct Picture { var time: Double, light: Double, edge: Double? }
    private let lock = NSLock()
    private var all: [Picture] = [], stream: SCStream?
    var pictures: [Picture] { lock.withLock { all } }
    func startOver() { lock.withLock { all = [] } }
    init?(_ filter: @escaping (SCShareableContent) -> SCContentFilter?, wide: Int, high: Int) {
        super.init()
        var ok: Bool?
        Task {
            do {
                let content = try await SCShareableContent.current
                guard let f = filter(content) else { ok = false; return }
                let c = SCStreamConfiguration()
                c.width = wide; c.height = high; c.minimumFrameInterval = CMTime(value: 1, timescale: 120); c.queueDepth = 6; c.showsCursor = false
                c.pixelFormat = kCVPixelFormatType_32BGRA
                let s = SCStream(filter: f, configuration: c, delegate: nil)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "film"))
                try await s.startCapture()
                stream = s; ok = true
            } catch { print("cannot film: \(error)"); ok = false }
        }
        _ = until(5) { ok != nil }
        if ok != true { return nil }
    }
    func stop() { stream?.stopCapture { _ in } }
    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first, info[.status] as? Int == SCFrameStatus.complete.rawValue,
              let p = b.imageBuffer else { return }
        CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
        let w = CVPixelBufferGetWidth(p), h = CVPixelBufferGetHeight(p), row = CVPixelBufferGetBytesPerRow(p), base = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to: UInt8.self)
        var sum = 0, edge: Double?
        for x in 0..<w {
            var column = 0
            for y in stride(from: h * 2 / 5, to: h * 3 / 5, by: 4) { let q = y * row + x * 4; column += Int(base[q]) + Int(base[q + 1]) + Int(base[q + 2]) }
            sum += column
            if edge == nil, column > (h / 20) * 24 { edge = Double(x) }
        }
        let picture = Picture(time: CMSampleBufferGetPresentationTimeStamp(b).seconds, light: Double(sum) / Double(w * h / 20 * 765), edge: edge)
        lock.withLock { all.append(picture) }
    }
}
/// Pictures much darker or brighter than both a moment before and a moment after.
func blinks(_ p: [Film.Picture]) -> Int {
    p.indices.filter { i in
        let before = p[..<i].filter { p[i].time - $0.time < 0.15 }.map(\.light), after = p[(i + 1)...].prefix { $0.time - p[i].time < 0.15 }.map(\.light)
        guard let b = before.max(), let a = after.max(), let bl = before.min(), let al = after.min() else { return false }
        return p[i].light < 0.7 * min(a, b) - 0.01 || p[i].light > 1.4 * max(al, bl) + 0.03
    }.count
}
func pace(_ p: [Film.Picture]) -> String {
    let gaps = zip(p.dropFirst(), p).map { ($0.time - $1.time) * 1000 }.sorted()
    guard gaps.count > 5 else { return "\(p.count) pictures" }
    return String(format: "%d pictures, every %.1f ms, 95%% within %.1f, longest %.1f", p.count, gaps[gaps.count / 2], gaps[gaps.count * 95 / 100], gaps.last!)
}
func glassesFilm() -> Film? {
    Film({ c in c.displays.first { d in NSScreen.screens.contains { $0.localizedName.contains("(simulated)") && $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == d.displayID } }.map { SCContentFilter(display: $0, excludingWindows: []) } }, wide: 960, high: 600)
}

let parts: [(String, () -> Void)] = [
    ("dump", { mainWindow?.dump(); shot("dump") }),
    ("tiles", {
        check("starts with monitor 1 chosen", chosen() == 1, "\(chosen())")
        for (name, count) in gallery {
            click(need(name + ",", role: "AXButton"))
            check("tile \(name): \(count) monitors, tile and title follow", until { monitors().count == count && need(name + ",", role: "AXButton").isSelected && find(name, role: "AXHeading") != nil }, "\(monitors().count)")
        }
        check("nothing written down as changed", (saved()?.layouts.count ?? -1) == 0, "\(saved().map { $0.layouts.map(\.name) } ?? [])")
    }),
    ("monitors", {
        fresh("Three")
        click(need("Add monitor", role: "AXButton"))
        check("plus in the map adds the fourth and chooses it", until { monitors().count == 4 && chosen() == 4 }, "\(monitors().count), chosen \(chosen())")
        pause(0.5); shot("added")
        click(need("Remove monitor 4", role: "AXButton", in: find("Your monitors around you")))
        check("cross on the monitor removes it", until { monitors().count == 3 })
        key("z", .maskCommand)
        check("undo brings it back", until { monitors().count == 4 })
        key("z", [.maskCommand, .maskShift])
        check("redo takes it away", until { monitors().count == 3 })
        key("n", .maskCommand)
        check("⌘N adds", until { monitors().count == 4 })
        click(monitor(2)); key("delete")
        check("Delete removes the chosen one", until { monitors()[2] == nil && monitors().count == 3 }, "\(monitors().keys)")
        check("and another is chosen", chosen() != 0)
        let was = chosen(); key("delete")
        check("Delete again removes the next", until { monitors().count == 2 }, "\(monitors().keys), chosen \(was)")
        for _ in 0..<4 { key("z", .maskCommand) }
        check("undo four times leads back to three", until { monitors().count == 3 && monitors()[2] != nil }, "\(monitors().keys)")
    }),
    ("drag", {
        fresh("Three"); pause(0.3)
        var a = monitor(3).centre
        let one = monitor(1).centre, scale = (a.x - one.x) / 44
        drag(a, CGPoint(x: a.x + 30, y: a.y - 60)) { shot("dragging") }
        check("a dragged monitor stays where it was dropped", near(place(3)?.yaw ?? 0, 44 + 30 / scale, 1.5) && near(place(3)?.pitch ?? 0, 60 / scale, 1.5), "\(place(3) as Any), scale \(scale)")
        check("and is chosen", chosen() == 3)
        a = monitor(3).centre
        drag(a, CGPoint(x: a.x, y: one.y - 4))
        check("near the horizon it snaps level", place(3)?.pitch == 0, "\(place(3) as Any)")
        a = monitor(3).centre
        drag(a, CGPoint(x: a.x, y: one.y - 4), flags: .maskCommand)
        check("with ⌘ it does not", abs(place(3)?.pitch ?? 0) > 0.2, "\(place(3) as Any)")
        key("z", .maskCommand); pause(0.4)
        check("undo takes back one drag", place(3)?.pitch == 0, "\(place(3) as Any)")
        key("z", .maskCommand); key("z", .maskCommand); pause(0.5)
        check("undo to the start: nothing changed is left", until { find("Put back") == nil })
        a = monitor(3).centre
        drag(a, monitor(1).centre)
        check("dropped on another they change places", near(place(3)?.yaw ?? 9, 0) && near(place(1)?.yaw ?? 9, 44, 0.5), "\(place(1) as Any) \(place(3) as Any)")
        pause(0.4)
        // Far out of the map and back in one go.
        a = monitor(2).centre
        drag(a, CGPoint(x: a.x - 300, y: a.y)); pause(0.4)
        shot("far-left")
        let map = need("Your monitors around you").frame
        check("dragged far out it is still in the map", map.insetBy(dx: -2, dy: -2).contains(monitor(2).frame), "\(monitor(2).frame) in \(map)")
        key("z", .maskCommand); key("z", .maskCommand)
    }),
    ("resize", {
        fresh("Three"); click(monitor(1)); pause(0.3)
        let f = monitor(1).frame, was = find("Size")?.value ?? ""
        drag(CGPoint(x: f.maxX, y: f.maxY), CGPoint(x: f.maxX + 60, y: f.maxY + 38)) { shot("resizing") }
        check("a pulled corner makes it larger", (place(1)?.width ?? 0) > 1.4, "\(place(1) as Any)")
        check("and pushes the others aside", abs(place(2)?.yaw ?? 0) > 46 && (place(3)?.yaw ?? 0) > 46, "\(place(2) as Any)")
        check("the slider followed", find("Size")?.value != was, was)
        key("z", .maskCommand); pause(0.4)
        check("one undo", find("Put back") == nil)
        drag(CGPoint(x: f.minX, y: f.minY), CGPoint(x: f.minX + 700, y: f.minY + 500)); pause(0.4)
        check("pulled through itself it stays at the smallest", near(place(1).map { atan($0.width / 2 / $0.distance) * 360 / .pi } ?? 0, 20, 0.5), "\(place(1) as Any)")
        shot("smallest-monitor")
        key("z", .maskCommand); pause(0.4)
    }),
    ("size", {
        fresh("Three"); click(monitor(1))
        let s = need("Size").frame
        drag(CGPoint(x: s.minX + s.width * 0.42, y: s.midY), CGPoint(x: s.minX + s.width * 0.8, y: s.midY))
        let w = place(1)?.width ?? 0
        check("slider makes it larger", w > 1.8, "\(w)")
        shot("sized")
        key("right")
        check("arrow keys go on from there", (place(1)?.width ?? 0) > w, "\(place(1)?.width ?? 0) after \(w)")
        key("z", .maskCommand); key("z", .maskCommand); pause(0.4)
        check("two undos", find("Put back") == nil)
        click(need("Text size")); pause(0.5)
        shot("text-menu")
        key("up"); key("return"); pause(0.5)
        check("text size chosen in its menu", place(1).map { $0.resolution != "standard" } ?? false, "\(place(1) as Any)")
        key("z", .maskCommand)
    }),
    ("controls", {
        check("the glasses answered", until(5) { need("Brightness").isEnabled })
        slide(need("Brightness"), 5 / 9, 1)
        check("brightness dragged to the end arrives", until { setting(10012) == 9 }, "\(setting(10012) as Any)")
        key("left")
        check("an arrow key takes one step", until { setting(10012) == 8 }, "\(setting(10012) as Any)")
        slide(need("Brightness"), 0, 0)
        check("a click at the start sets the lowest", until { setting(10012) == 0 }, "\(setting(10012) as Any)")
        for (name, n) in [("Shade", 1), ("Theater", 2), ("Clear", 0)] {
            click(need(name, role: "AXButton"))
            check("tint \(name)", until { setting(10023) == n && need(name, role: "AXButton").isSelected }, "\(setting(10023) as Any)")
        }
        slide(need("Colour"), 0.5, 0)
        check("colour to the warm end", until { setting(10272) == 0 }, "\(setting(10272) as Any)")
        slide(need("Colour"), 0, 1)
        check("colour to the cool end", until { setting(10272) == 8 }, "\(setting(10272) as Any)")
        pause(0.5); shot("controls")
        slide(need("Colour"), 1, 0.5)
        check("and back to the middle", until { setting(10272) == 4 }, "\(setting(10272) as Any)")
        for name in ["Low heat", "Fade when I look down"] {
            let was = need(name).value
            click(need(name)); check("\(name) switches", until { need(name).value != was })
            click(need(name)); check("\(name) switches back", until { need(name).value == was })
        }
    }),
    ("sound", {
        guard let outputs = find("Sound comes from")?.children, outputs.count > 1, let was = outputs.first(where: { $0.isSelected }), let other = outputs.first(where: { $0.name.contains("Speakers") }) else { return print("SKIP sound: only one output") }
        let old = was.name, new = other.name
        click(other)
        check("another output is chosen", until { need(new, role: "AXButton").isSelected })
        let device = output(), loud = volume(of: device)
        slide(need("Volume"), Double(loud), 0.2)
        check("volume arrives at macOS", until { abs(volume(of: device) - 0.2) < 0.04 }, "\(volume(of: device))")
        setVolume(of: device, loud)
        check("a change made elsewhere shows", until { abs((Double(need("Volume").value) ?? -1) - Double(loud)) < 0.02 }, "\(need("Volume").value), \(loud)")
        click(need(old, role: "AXButton"))
        check("and the first output again", until { need(old, role: "AXButton").isSelected && output() != device })
    }),
    ("keyboard", {
        fresh("Three")
        click(monitor(1)); key("right"); key("right"); key("up")
        check("arrow keys move the chosen monitor a degree", near(place(1)?.yaw ?? 0, 2) && near(place(1)?.pitch ?? 0, 1), "\(place(1) as Any)")
        for _ in 0..<3 { key("z", .maskCommand) }
        check("undone", until { find("Put back") == nil })
        var seen: [String] = []
        for i in 0..<24 {
            key("tab")
            let e = (Element(e: app).read(kAXFocusedUIElementAttribute) as AXUIElement?).map(Element.init(e:))
            let name = e.map { $0.name.isEmpty ? $0.role : $0.name } ?? "nothing"
            if i > 0, name == seen.first { break }
            seen.append(name)
        }
        print("     Tab goes through: \(seen.joined(separator: ", "))")
        shot("tabbed")
        for i in ["2", "4"] { key(i, .maskCommand); pause(0.3) }
        check("⌘4 chooses the fourth layout", until { need("Three,", role: "AXButton").isSelected })
    }),
    ("save", {
        fresh("Two"); click(need("Save as a layout of my own")); pause(0.6)
        type("Checked"); shot("naming"); key("return"); pause(0.6)
        check("saved under a name", saved()?.layouts.contains { $0.name == "Checked" } ?? false, "\(saved()?.layouts.map(\.name) ?? [])")
        check("and shown", find("Checked", role: "AXHeading") != nil)
        shot("own")
        click(need("Rename or delete Checked")); pause(0.4); key("down"); key("return"); pause(0.6)
        key("a", .maskCommand); type("Again"); key("return"); pause(0.5)
        check("renamed", find("Again", role: "AXHeading") != nil)
        click(need("Rename or delete Again")); pause(0.4); key("down"); key("down"); key("return"); pause(0.6)
        check("deleted", saved()?.layouts.contains { $0.name == "Again" } == false)
    }),
    ("window", {
        fresh("Three")
        let big = mainWindow!.frame.size
        resizeWindow(to: CGSize(width: 600, height: 400))
        let f = mainWindow!.frame
        check("the smallest window is 920 × 640", near(f.width, 920, 1) && near(f.height, 640, 1), "\(f)")
        shot("smallest")
        let outside = mainWindow!.all().filter { !$0.name.isEmpty && $0.isEnabled && $0.role != "AXScrollArea" && $0.frame.width > 0 && !f.insetBy(dx: -1, dy: -1).contains($0.frame) }
        check("everything is inside it", outside.isEmpty, "\(outside.map { "\($0.name) \($0.frame)" })")
        click(need("Preview")); pause(1); shot("smallest-preview")
        let m = need("Back to the map").frame
        drag(CGPoint(x: m.minX - 200, y: m.maxY + 150), CGPoint(x: m.minX - 50, y: m.maxY + 150)); shot("preview-turned")
        click(need("Back to the map")); pause(0.3)
        resizeWindow(to: big)
        key("w", .maskCommand); pause(0.6)
        check("⌘W closes it", mainWindow == nil)
        let p = openPanel()
        click(need("Open Horizon", in: p))
        check("the panel opens it again", until(3) { mainWindow != nil })
        pause(0.5)
        check("in front, in the same size", NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && mainWindow.map { near($0.frame.width, big.width, 2) } ?? false, "\(mainWindow?.frame as Any), was \(big)")
        check("and the panel is gone", panel() == nil)
        click(need("Two,", role: "AXButton")); check("and it works", until { monitors().count == 2 })
        key("z", .maskCommand)
        click(need("Add monitor", role: "AXButton")); pause(0.3); key("z", .maskCommand)
        check("undo works in the window opened again", until { monitors().count == 2 }, "\(monitors().count)")
    }),
    ("settings", {
        key(",", .maskCommand)
        func settings() -> Element? { windows.first { ($0.read(kAXTitleAttribute) as String?) != "Horizon" && $0.frame.height > 300 } }
        guard until(3, { settings() != nil }) else { return check("⌘, opens Settings", false) }
        pause(0.5)
        for name in ["Picture", "Shortcuts", "Notes", "Your Mac", "Glasses"] {
            click(need(name, in: settings())); pause(0.5)
            shot("settings-" + name)
        }
        for (name, n) in [("Turn the screens off when you take them off", 10009), ("Steady the picture in a car or train", 0x28A7)] {
            let e = need(name, role: "AXCheckBox", in: settings()), was = setting(n)
            click(CGPoint(x: e.frame.maxX - 12, y: e.frame.midY))
            check("\(name) arrives", until { setting(n) != was }, "\(setting(n) as Any)")
        }
        click(need("Turn off when not used", role: "AXPopUpButton", in: settings())); pause(0.4); key("down"); key("return")
        check("Turn off when not used arrives", until { setting(10247) == 3 }, "\(setting(10247) as Any)")
        click(need("Picture", in: settings())); pause(0.4)
        key("w", .maskCommand); pause(0.4)
        check("⌘W closes Settings only", settings() == nil && mainWindow != nil)
    }),
    ("menubar", {
        var p = openPanel()
        shot("panel")
        print("     size \(p.frame.size)")
        click(need("Two,", in: p)); check("a layout chosen in the panel", until { monitors().count == 2 && panel() != nil })
        click(need("Add monitor", in: panel())); check("plus in its map", until { monitors(in: panel()).count == 3 })
        click(need("Remove monitor 3", in: panel())); check("cross in its map", until { monitors(in: panel()).count == 2 })
        slide(need("Brightness", in: panel()), 0.5, 1); check("brightness", until { setting(10012) == 9 }, "\(setting(10012) as Any)")
        let had = displays()
        click(need("Start", in: panel()))
        check("starts from the panel", until(12) { says("On, in the glasses") }); pointer = CGEvent(source: nil)!.location
        check("the panel stays open", panel() != nil)
        if panel() == nil { front(); p = openPanel() }
        shot("panel-running")
        click(need("Pause", in: panel())); check("pauses", until { says("Paused") })
        click(need("Show", in: panel())); check("goes on", until { says("On, in the glasses") })
        click(need("Recenter", in: panel()))
        click(need("Stop", in: panel()))
        check("stops, displays as before", until(8) { says("XREAL") && displays() == had }, displays() + " was " + had)
        if panel() == nil { front(); _ = openPanel() }
        click(need("Settings", role: "AXButton", in: panel())); pause(0.8)
        check("opens Settings", windows.contains { ($0.read(kAXTitleAttribute) as String?) != "Horizon" && $0.frame.height > 300 })
        key("w", .maskCommand); front()
        click(need("Quit", in: openPanel()))
        let gone = until(9) { kill(pid, 0) != 0 }
        print("\(gone ? "PASS" : "FAIL") Quit ends it"); if !gone { failures += 1 }
    }),
    ("menu", {
        // Wearing the glasses: everything from the menu, which must stay open.
        fresh("Three")
        key("b", .maskCommand)
        guard until(12, { says("On, in the glasses") }) else { return check("starts", false) }
        pause(4); front(); pointer = CGEvent(source: nil)!.location
        let n = count()
        var p = openPanel(); shot("menu-open")
        print("     size \(p.frame.size)")
        func isOpen(_ what: String) { pause(1.5); pointer = CGEvent(source: nil)!.location; check("the menu is still open after \(what)", panel() != nil); if panel() == nil { front(); _ = openPanel() }; p = panel()! }
        let size = p.frame.size
        click(monitor(3, in: p)); check("a click in its map chooses", until { need("Monitor 3", role: "AXButton", in: p).isSelected }); shot("menu-chosen")
        slide(need("Curve", role: "AXSlider", in: p), 0, 0.5); check("bends that one only", until { near(place(3)?.curve ?? 0, 0.5, 0.01) && place(1)?.curve == 0 }, "\(place(3) as Any)")
        click(need("All monitors", role: "AXButton", in: p)); check("choosing all moves nothing in it", panel()?.frame.size == size)
        let a = monitor(3, in: p).centre, was = displays()
        drag(a, CGPoint(x: a.x, y: a.y - 70), seconds: 1) { pause(0.7); check("displays wait while the hand is down", displays() == was) }
        check("dragged", until { (place(3)?.pitch ?? 0) > 15 }, "\(place(3) as Any)")
        isOpen("a drag"); check("and displays wait while it is open", displays() == was)
        click(need("Add monitor", role: "AXButton", in: p)); check("one more, for real", until(8) { count() == n + 1 }); isOpen("a new display")
        click(need("Remove monitor 4", in: p)); check("and gone", until(8) { count() == n }); isOpen("a display going")
        click(need("Tidy up", in: p)); isOpen("Tidy up"); shot("menu-tidied")
        key("z", .maskCommand, anywhere: true); isOpen("⌘Z")
        key("escape", anywhere: true); check("Escape closes it", until { panel() == nil })
        check("then the displays follow", until(5) { displays() != was }, displays())
        front(); key(".", .maskCommand); _ = until(8) { says("XREAL") }
    }),
    ("running", {
        fresh("One")
        let had = displays(), n = count()
        key("b", .maskCommand)
        check("⌘B starts", until(12) { says("On, in the glasses") }); pointer = CGEvent(source: nil)!.location
        pause(3); shot("running")
        for (name, monitors) in gallery.filter({ ["Two", "Three", "Four", "Stacked"].contains($0.0) }) {
            let began = Date()
            click(need(name + ",", role: "AXButton"))
            check("tile \(name) while running", until(8) { count() == n + monitors }, "\(count() - n) monitors")
            print("     after \(Int(-began.timeIntervalSinceNow * 1000)) ms"); pause(1.2)
            pointer = CGEvent(source: nil)!.location
        }
        click(need("Add monitor", role: "AXButton")); check("add while running", until(8) { count() == n + 3 }); pause(1)
        key("z", .maskCommand); check("undo while running", until(8) { count() == n + 2 }); pause(1)
        key("p", .maskCommand); check("⌘P pauses", until { says("Paused") }); shot("paused")
        key("p", .maskCommand); check("and goes on", until { says("On, in the glasses") })
        click(need("Bring an app to this monitor")); pause(0.4); shot("apps-menu"); key("escape")
        click(need("Stop", role: "AXButton"))
        check("Stop puts the displays back", until(8) { says("XREAL") && displays() == had }, displays() + " was " + had)
        check("nothing left to say", !says("macOS"), "")
        shot("stopped")
    }),
    ("bend", {
        // Without a session: the sliders in the main window.
        fresh("Ultrawide")
        click(monitor(1))
        slide(need("Transparency"), 0, 1); check("transparency to its end is 70%", until { near(level("Transparency"), 0.7) }, "\(level("Transparency"))")
        key("z", .maskCommand); check("undo", until { level("Transparency") == 0 }, "\(level("Transparency"))")
        slide(need("Curve"), 0, 0.845); check("the mark catches the suggested curve", until { near(level("Curve"), 0.85, 0.001) }, "\(level("Curve"))")
        key("z", .maskCommand); check("undo is flat", until { level("Curve") == 0 })
        slide(need("Size"), 0.33, 0.8); slide(need("Size"), 0.8, (41.1 - 20) / 65 + 0.005); check("the mark catches the size that fits", until { near(level("Size"), 41.1, 0.1) }, "\(level("Size"))")
        for _ in 0..<2 { key("z", .maskCommand) }
    }),
    ("curves", {
        // One monitor bent, the others flat; then all.
        fresh("Three"); click(monitor(3))
        slide(need("Curve"), 0, 1); check("only the chosen one is bent", until { place(3)?.curve == 1 && place(1)?.curve == 0 && place(2)?.curve == 0 }, "\(place(3) as Any)")
        click(need("All monitors", role: "AXButton")); check("all: the value says mixed", until { near(level("Curve"), 0.33, 0.01) }, "\(level("Curve"))")
        slide(need("Curve"), 1.0 / 3, 0.5); check("then all are bent alike", until { (1...3).allSatisfy { near(place($0)?.curve ?? -1, 0.5, 0.01) } })
        key("z", .maskCommand); check("undo bends only the third", until { place(3)?.curve == 1 && place(1)?.curve == 0 })
        key("z", .maskCommand); check("and undo is flat", until { find("Put back") == nil })
        // The same for how far one leans.
        click(monitor(3)); slide(need("Lean"), 0.5, 0.8); check("only the chosen one leans", until { near(place(3)?.lean ?? 0, 12, 1) && place(1)?.lean == 0 && place(2)?.lean == 0 }, "\(place(3) as Any)"); shot("lean-back")
        slide(need("Lean"), 0.8, 0); check("its end is 20° forward", until { place(3)?.lean == -20 }, "\(place(3) as Any)"); shot("lean-forward")
        let was = place(3)?.width ?? 0, one = monitor(3).frame
        drag(CGPoint(x: one.maxX, y: one.minY), CGPoint(x: one.maxX + 25, y: one.minY - 16)); check("its upper corner is where it is drawn, and pulls", until { (place(3)?.width ?? 0) > was * 1.05 }, "\(place(3) as Any)")
        key("z", .maskCommand); slide(need("Lean"), 0, 0.51); check("the mark catches facing the wearer", until { place(3)?.lean == 0 }, "\(place(3) as Any)")
        click(need("All monitors", role: "AXButton")); slide(need("Lean"), 0.5, 0.7); check("all lean", until { (1...3).allSatisfy { near(place($0)?.lean ?? 0, 8, 1) } })
        for _ in 0..<4 { key("z", .maskCommand) }
        check("undo: all face the wearer", until { find("Put back") == nil })
        let m = need("Your monitors around you").frame
        click(monitor(1)); click(CGPoint(x: m.midX, y: m.maxY - 40)); check("a click on the empty sky chooses all", until { need("All monitors", role: "AXButton").isSelected })
        click(monitor(1))
    }),
    ("tidy", {
        fresh("Three"); pause(0.3)
        click(need("Tidy up")); pause(0.5); check("a built-in layout stays", find("Put back") == nil); shot("tidy-nothing")
        let a = monitor(3).centre
        drag(a, CGPoint(x: a.x + 14, y: a.y - 12), flags: .maskCommand)
        check("crooked", abs(place(3)?.pitch ?? 0) > 0.5, "\(place(3) as Any)"); shot("tidy-before")
        click(need("Tidy up")); check("level again", until { near(place(3)?.pitch ?? 9, 0) && near((place(3)?.yaw ?? 0) + (place(2)?.yaw ?? 9), 0) }, "\(place(3) as Any)"); pause(0.5); shot("tidy-after")
        key("z", .maskCommand); check("one undo is crooked again", until { abs(place(3)?.pitch ?? 0) > 0.5 })
        key("z", .maskCommand); check("and one more as it came", until { find("Put back") == nil })
        // Far off, not only slipped: still one row with even gaps, and nobody has changed sides.
        let b = monitor(2).centre, c = monitor(3).centre
        drag(b, CGPoint(x: b.x - 40, y: b.y + 24), flags: .maskCommand); drag(c, CGPoint(x: c.x + 30, y: c.y - 30), flags: .maskCommand); shot("tidy-mess-before")
        check("a mess", abs(place(2)?.pitch ?? 0) > 2 && abs(place(3)?.pitch ?? 0) > 2, "\(place(2) as Any) \(place(3) as Any)")
        click(need("Tidy up")); check("a row again", until { (1...3).allSatisfy { near(place($0)?.pitch ?? 9, 0) } && near(place(2)?.yaw ?? 0, -44, 0.3) && near(place(3)?.yaw ?? 0, 44, 0.3) }, "\(place(2) as Any) \(place(3) as Any)"); pause(0.6); shot("tidy-mess-after")
        let tidy = (1...3).map { place($0) }
        pause(2.6); click(need("Tidy up")); pause(0.5); check("twice changes nothing", tidy == (1...3).map { place($0) }); shot("tidy-twice")
        for _ in 0..<3 { key("z", .maskCommand) }
        check("undo to the start", until { find("Put back") == nil })
    }),
    ("bar", {
        fresh("One")
        key("b", .maskCommand)
        guard until(12, { says("On, in the glasses") }) else { return check("starts", false) }
        pause(3); front(); pointer = CGEvent(source: nil)!.location
        func bar() -> Element? { windows.first { ($0.read(kAXTitleAttribute) as String?) == "Quick bar" } }
        click(need("Quick bar", role: "AXButton")); check("the button opens it", until { bar() != nil })
        let inFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        key("escape"); check("Escape closes it", until { bar() == nil })
        key("b", [.maskControl, .maskAlternate]); check("⌃⌥B opens it", until { bar() != nil })
        guard let b = bar() else { return }
        click(need("Curve", role: "AXButton", in: b)); pause(0.3)
        slide(need("Curve", role: "AXSlider", in: b), 0, 1)
        check("its slider bends", until { near(level("Curve", in: b), 1) }, "\(level("Curve", in: b))")
        if let id = windowIDs().first { shot("bar", of: id) }
        click(need("Add monitor", role: "AXButton")); pause(3); pointer = CGEvent(source: nil)!.location
        key("b", [.maskControl, .maskAlternate], anywhere: true); if bar() == nil { key("b", [.maskControl, .maskAlternate], anywhere: true) }
        if let b = bar() {
            click(need("Monitor 2", role: "AXButton", in: b)); check("another monitor in one click, the bar stays", until { need("Monitor 2", role: "AXButton", in: b).isSelected } && bar() != nil)
            click(need("Monitor 1", role: "AXButton", in: b))
        }
        guard let b = bar() else { return check("the bar is there", false) }
        click(need("Height", role: "AXButton", in: b)); pause(0.3)
        slide(need("Height", role: "AXSlider", in: b), 0.5, 0.6); check("height", until { (place(1)?.pitch ?? 0) > 3 }, "\(place(1) as Any)")
        slide(need("Height", role: "AXSlider", in: b), 0.6, 0.5)
        check("the app in front is still the same", NSWorkspace.shared.frontmostApplication?.processIdentifier == inFront)
        move(CGPoint(x: b.frame.midX, y: b.frame.maxY + 200))
        check("goes by itself", until(8) { bar() == nil })
        key("b", [.maskControl, .maskAlternate]); check("and comes again", until { bar() != nil })
        key("b", [.maskControl, .maskAlternate]); check("and the same keys close it", until { bar() == nil })
        front(); for _ in 0..<4 { key("z", .maskCommand) }
        key(".", .maskCommand); _ = until(8) { says("XREAL") }
    }),
    ("film", {
        fresh("One")
        key("b", .maskCommand)
        guard until(12, { says("On, in the glasses") }) else { return check("starts", false) }
        pause(5); front(); pointer = CGEvent(source: nil)!.location
        let id = windowIDs().first ?? 0
        guard let glasses = glassesFilm(), let window = Film({ c in c.windows.first { $0.windowID == id }.map { SCContentFilter(desktopIndependentWindow: $0) } }, wide: 560, high: 380) else { return check("can film", false) }
        pause(0.5)
        // Side to side with ⌘, so that nothing catches it.
        let a = monitor(1).centre, scale = monitor(1).frame.width / 41.1
        move(a); guard isOurs(a) else { stop("not Horizon's") }
        mouse(.leftMouseDown, a, flags: .maskCommand); pause(0.05)
        glasses.startOver(); window.startOver()
        var hand: [(Double, Double)] = []
        let began = CACurrentMediaTime()
        while CACurrentMediaTime() - began < 6 {
            let t = CACurrentMediaTime() - began, x = sin(t * 3) * 8
            mouse(.leftMouseDragged, CGPoint(x: a.x + x * scale, y: a.y), flags: .maskCommand)
            hand.append((CACurrentMediaTime(), x)); pause(1.0 / 125)
        }
        let g = glasses.pictures, w = window.pictures
        shot("filmed")
        mouse(.leftMouseUp, pointer, flags: .maskCommand); pause(0.5)
        print("     window: \(pace(w))"); print("     glasses: \(pace(g)); light \(g.map(\.light).min() ?? 0) to \(g.map(\.light).max() ?? 0)")
        let edges = g.filter { $0.edge != nil }.map { ($0.time, $0.edge!) }
        // The delay at which the edge follows the hand best, and what is left over then.
        func off(_ lag: Double) -> Double {
            var j = 0, pairs: [(Double, Double)] = []
            for (t, e) in edges { while j + 1 < hand.count, hand[j + 1].0 <= t - lag { j += 1 }; if hand[j].0 <= t - lag { pairs.append((hand[j].1, e)) } }
            guard pairs.count > 50 else { return .infinity }
            let n = Double(pairs.count), mx = pairs.map(\.0).reduce(0, +) / n, my = pairs.map(\.1).reduce(0, +) / n
            let k = pairs.map { ($0.0 - mx) * ($0.1 - my) }.reduce(0, +) / pairs.map { ($0.0 - mx) * ($0.0 - mx) }.reduce(0, +)
            return (pairs.map { pow($0.1 - my - k * ($0.0 - mx), 2) }.reduce(0, +) / n).squareRoot()
        }
        let best = stride(from: 0, to: 0.2, by: 0.002).min { off($0) < off($1) } ?? 0
        print("     the monitor follows the hand by \(Int(best * 1000)) ms, leaving \(String(format: "%.2f", off(best) / 22.7))° of unevenness")
        check("the window keeps up while dragging", w.count > 250, pace(w))
        check("the glasses follow without blinks", g.count > 250 && blinks(g) == 0, "\(blinks(g)) blinks; \(pace(g))")
        check("and within 60 ms", best < 0.06 && off(best) < 22.7 * 0.6, "\(best)")
        key("z", .maskCommand); pause(1)
        key("p", .maskCommand); pause(1.5)
        glasses.stop(); window.stop(); pause(0.3)
        if let still = glassesFilm() { pause(0.6); print("     paused, light in the glasses: \(still.pictures.last?.light ?? -1)"); check("Pause clears the glasses", (still.pictures.last?.light ?? 1) < 0.004); still.stop() }
        key("p", .maskCommand); key(".", .maskCommand)
        _ = until(8) { says("XREAL") }
    }),
]

_ = until(5) { mainWindow != nil }
front()
for name in arguments.count > 5 ? Array(arguments.dropFirst(5)) : parts.map(\.0) {
    guard let part = parts.first(where: { $0.0 == name }) else { print("? \(name)"); continue }
    print("== \(name)")
    part.1()
}
exit(failures == 0 ? 0 : 1)

