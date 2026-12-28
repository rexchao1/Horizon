import AppKit
import Carbon.HIToolbox

/// System-wide shortcuts through Carbon, which needs no Accessibility or Input Monitoring permission.
@MainActor
final class HotKeys {
    struct Key: Hashable {
        var code: Int
        var shift = false
    }

    private var references: [EventHotKeyRef] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?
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
            MainActor.assumeIsolated { me.actions[number]?() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        for (i, (key, action)) in keys.enumerated() {
            let id = UInt32(i + 1)
            var reference: EventHotKeyRef?
            let modifiers = UInt32(controlKey | optionKey | (key.shift ? shiftKey : 0))
            if RegisterEventHotKey(UInt32(key.code), modifiers, EventHotKeyID(signature: 0x485A_4B59, id: id), GetApplicationEventTarget(), 0, &reference) == noErr, let reference {
                references.append(reference)
                actions[id] = action
            } else { refused.append(key) }
        }
    }

    func unregister() {
        references.forEach { UnregisterEventHotKey($0) }
        references = []
        actions = [:]
        refused = []
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
