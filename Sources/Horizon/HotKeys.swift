import AppKit
import Carbon.HIToolbox

/// System-wide shortcuts through Carbon, which needs no Accessibility or Input Monitoring permission.
@MainActor
final class HotKeys {
    struct Key: Hashable {
        var code: Int
        var shift = false
        /// Without Control and Option. Taken from every app, so only for a moment.
        var isBare = false
    }

    private var references: [Key: (id: UInt32, reference: EventHotKeyRef)] = [:]
    private var actions: [UInt32: (key: Key, act: () -> Void)] = [:]
    private var handler: EventHandlerRef?
    private var last: UInt32 = 0
    /// Shortcuts another app already holds.
    private(set) var refused: [Key] = []

    /// All are Control-Option, optionally with Shift.
    func register(_ keys: [Key: () -> Void]) {
        unregister()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let me = Unmanaged<HotKeys>.fromOpaque(context!).takeUnretainedValue()
            let number = id.id
            MainActor.assumeIsolated {
                guard let a = me.actions[number] else { return }
                Events.note("shortcut", ["for": Events.name(of: a.key)])
                a.act()
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        for (key, action) in keys where !add(key, action) { refused.append(key); Events.note("shortcut refused", ["for": Events.name(of: key)]) }
    }

    /// One more beside those registered.
    @discardableResult
    func add(_ key: Key, _ action: @escaping () -> Void) -> Bool {
        guard handler != nil, references[key] == nil else { return false }
        last += 1
        var reference: EventHotKeyRef?
        let modifiers = key.isBare ? 0 : UInt32(controlKey | optionKey | (key.shift ? shiftKey : 0))
        guard RegisterEventHotKey(UInt32(key.code), modifiers, EventHotKeyID(signature: 0x485A_4B59, id: last), GetApplicationEventTarget(), 0, &reference) == noErr, let reference else { return false }
        references[key] = (last, reference)
        actions[last] = (key, action)
        return true
    }

    func remove(_ key: Key) {
        guard let r = references.removeValue(forKey: key) else { return }
        UnregisterEventHotKey(r.reference)
        actions[r.id] = nil
    }

    func unregister() {
        references.values.forEach { UnregisterEventHotKey($0.reference) }
        references = [:]
        actions = [:]
        refused = []
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
