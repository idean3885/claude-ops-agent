import Carbon

/// 전역 단축키 Control-Option-Command-L (ADR-0051 「단축키는 Control-Option-Command-L 로 둔다」).
final class GlobalHotKey {
    private static var onPress: (() -> Void)?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    /// 등록 결과 OSStatus 를 돌려준다. 0 이면 등록됐다.
    func register(onPress: @escaping () -> Void) -> OSStatus {
        GlobalHotKey.onPress = onPress
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installStatus = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            GlobalHotKey.onPress?()
            return noErr
        }, 1, &spec, nil, &handlerRef)
        guard installStatus == noErr else { return installStatus }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D425057), id: 1)   // 'MBPW'
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        return RegisterEventHotKey(UInt32(kVK_ANSI_L), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}
