import AudioToolbox
import CoreAudio
import Foundation

/// The Mac's sound outputs: which there are, which one is used, and how loud it is. Follows changes made elsewhere.
/// All work happens on its own queue, because a sleeping Bluetooth or USB device can hold up a question for a while.
public final class SoundOutput: @unchecked Sendable {
    public struct Device: Identifiable, Equatable, Sendable {
        /// Stays the same when the device is plugged in again.
        public var id: String
        public var name: String
        /// SF Symbol.
        public var symbol: String
        public var isGlasses: Bool
    }

    public struct State: Equatable, Sendable {
        public var devices: [Device] = []
        public var currentID: String?
        /// 0 to 1, of the current output; 0 while muted. macOS's own main volume, which it also makes in software for some
        /// devices without one. Nil when it does neither, as for most displays.
        public var volume: Double?
        /// The newest change from here that `volume` and `currentID` already show.
        public var settled = 0
    }

    private let queue = DispatchQueue(label: "Horizon sound", qos: .userInitiated)
    private let onChange: @Sendable (State) -> Void
    private let lock = NSLock()
    private var ticket = 0
    private var wantedVolume: (value: Double, ticket: Int)?

    // Of the queue alone.
    private var state = State()
    private var isRunning = false
    private var watched: AudioObjectID?
    private var isDue = false
    private var listener: AudioObjectPropertyListenerBlock?

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let ofSystem = [address(kAudioHardwarePropertyDevices), address(kAudioHardwarePropertyDefaultOutputDevice)]
    private static let ofDevice = [volumeAddress, muteAddress, address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput)]
    private static let volumeAddress = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    private static let muteAddress = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)

    /// `onChange` is called on a queue of its own.
    public init(onChange: @escaping @Sendable (State) -> Void) { self.onChange = onChange }

    public func start() {
        queue.async { [self] in
            guard !isRunning else { return }
            isRunning = true
            listener = { [weak self] _, _ in self?.changed() }
            for var a in Self.ofSystem { AudioObjectAddPropertyListenerBlock(Self.system, &a, queue, listener!) }
            update()
        }
    }

    public func stop() {
        queue.sync {
            guard isRunning else { return }
            isRunning = false
            for var a in Self.ofSystem { AudioObjectRemovePropertyListenerBlock(Self.system, &a, queue, listener!) }
            watch(nil)
            listener = nil
        }
    }

    /// Of several in a row only the last is set. `State.settled` reaches the number returned once it is done.
    @discardableResult
    public func setVolume(_ v: Double) -> Int {
        let t = lock.withLock { () -> Int in
            ticket += 1
            wantedVolume = (min(max(v, 0), 1), ticket)
            return ticket
        }
        queue.async { [self] in
            guard let w = lock.withLock({ () -> (value: Double, ticket: Int)? in defer { wantedVolume = nil }; return wantedVolume }) else { return }
            if let id = Self.current {
                // As the volume keys do.
                if w.value > 0, Self.get(id, Self.muteAddress, UInt32(0)) == 1 { Self.set(id, Self.muteAddress, UInt32(0)) }
                Self.set(id, Self.volumeAddress, Float32(w.value))
            }
            state.settled = max(state.settled, w.ticket)
            update()
        }
        return t
    }

    /// Makes it the Mac's output, for every app.
    @discardableResult
    public func setOutput(_ id: String) -> Int {
        let t = lock.withLock { ticket += 1; return ticket }
        queue.async { [self] in
            if let device = Self.outputs().first(where: { Self.text($0, kAudioDevicePropertyDeviceUID) == id }) {
                Self.set(Self.system, Self.address(kAudioHardwarePropertyDefaultOutputDevice), device)
                // macOS takes a moment; until then it still names the old one.
                let end = Date(timeIntervalSinceNow: 1)
                while Self.current != device, Date() < end { Thread.sleep(forTimeInterval: 0.01) }
            }
            state.settled = max(state.settled, t)
            update()
        }
        return t
    }

    // MARK: on the queue

    /// Several come at once, for instance one for each channel.
    private func changed() {
        guard isRunning, !isDue else { return }
        isDue = true
        queue.asyncAfter(deadline: .now() + 0.03) { [self] in isDue = false; update() }
    }

    private func update() {
        guard isRunning else { return }
        let id = Self.current
        watch(id)
        state.devices = Self.outputs().compactMap(Self.describe)
        state.currentID = id.flatMap { Self.text($0, kAudioDevicePropertyDeviceUID) }
        state.volume = id.flatMap(Self.volume)
        onChange(state)
    }

    private func watch(_ id: AudioObjectID?) {
        guard id != watched, let listener else { return }
        // Fails without harm for a device that is gone.
        if let old = watched { for var a in Self.ofDevice { AudioObjectRemovePropertyListenerBlock(old, &a, queue, listener) } }
        watched = id
        if let id { for var a in Self.ofDevice where AudioObjectHasProperty(id, &a) { AudioObjectAddPropertyListenerBlock(id, &a, queue, listener) } }
    }

    // MARK: CoreAudio

    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func get<T>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ empty: T) -> T? {
        var a = a, v = empty, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    @discardableResult
    private static func set<T>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: T) -> Bool {
        var a = a, v = v
        return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v) == noErr
    }

    private static func text(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = address(s), size = UInt32(MemoryLayout<CFString?>.size), v: Unmanaged<CFString>?
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) } == noErr ? v?.takeRetainedValue() as String? : nil
    }

    private static var current: AudioObjectID? {
        Self.get(system, address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    /// What macOS itself would offer.
    private static func outputs() -> [AudioObjectID] {
        var a = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).filter {
            get($0, address(kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput), UInt32(0)) == 1
                && get($0, address(kAudioDevicePropertyIsHidden), UInt32(0)) != 1
        }
    }

    private static func volume(_ id: AudioObjectID) -> Double? {
        var a = volumeAddress, canSet = DarwinBoolean(false)
        guard AudioObjectHasProperty(id, &a), AudioObjectIsPropertySettable(id, &a, &canSet) == noErr, canSet.boolValue,
              let v = get(id, a, Float32(0)) else { return nil }
        return get(id, muteAddress, UInt32(0)) == 1 ? 0 : Double(v)
    }

    private static func describe(_ id: AudioObjectID) -> Device? {
        guard let uid = text(id, kAudioDevicePropertyDeviceUID), let name = text(id, kAudioObjectPropertyName) else { return nil }
        let transport = get(id, address(kAudioDevicePropertyTransportType), UInt32(0)) ?? 0
        let model = text(id, kAudioDevicePropertyModelUID) ?? ""
        let source = get(id, address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput), UInt32(0)) ?? 0
        let glasses = isGlasses(name: name, model: model)
        return Device(id: uid, name: name, symbol: glasses ? "eyeglasses" : symbol(name: name, transport: transport, source: source), isGlasses: glasses)
    }

    /// 3318 is XREAL's USB vendor; macOS puts it in the model of USB sound devices.
    static func isGlasses(name: String, model: String) -> Bool { name.localizedCaseInsensitiveContains("xreal") || model.contains(":3318:") }

    static func symbol(name: String, transport: UInt32, source: UInt32) -> String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return source == 0x6864_706E /* 'hdpn' */ ? "headphones" : "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            // The user may have renamed them, but the usual name keeps the kind: "… AirPods Pro".
            let n = name.lowercased()
            return n.contains("airpods pro") ? "airpodspro" : n.contains("airpods max") ? "airpodsmax" : n.contains("airpods") ? "airpods"
                : n.contains("speaker") ? "hifispeaker" : "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "waveform"
        default: return "hifispeaker"
        }
    }
}
