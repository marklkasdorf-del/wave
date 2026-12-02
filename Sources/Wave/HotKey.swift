import Carbon.HIToolbox

/// Global hotkey (Control+Option+W) via Carbon; needs no permission.
@MainActor
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    nonisolated(unsafe) static var action: (@MainActor () -> Void)?

    /// Returns false if the shortcut is already taken by something else.
    func register(_ action: @escaping @MainActor () -> Void) -> Bool {
        HotKey.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            Task { @MainActor in HotKey.action?() }
            return noErr
        }, 1, &spec, nil, &handler)
        let id = EventHotKeyID(signature: OSType(0x57415645), id: 1)   // 'WAVE'
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_W), UInt32(controlKey | optionKey), id,
                                         GetApplicationEventTarget(), 0, &ref)
        return status == noErr
    }
}
