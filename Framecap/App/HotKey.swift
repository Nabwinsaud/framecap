import Carbon.HIToolbox

/// System-wide shortcut via Carbon's RegisterEventHotKey: works from any app and
/// needs no Accessibility permission.
@MainActor
enum HotKey {
    private static var action: (() -> Void)?
    private static var hotKeyRef: EventHotKeyRef?

    static let label = "⌥⌘R"

    static func registerOptionCommandR(_ action: @escaping () -> Void) {
        guard hotKeyRef == nil else { return }
        self.action = action

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            MainActor.assumeIsolated { HotKey.action?() }   // Carbon delivers on the main thread
            return noErr
        }, 1, &spec, nil, nil)

        let id = EventHotKeyID(signature: OSType(0x4643_4150), id: 1)   // 'FCAP'
        RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(optionKey | cmdKey), id,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}
