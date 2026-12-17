import Carbon
import NookModules

/// 모듈 하나의 전역 단축키 (#1488). 셸이 설치된 모듈의 것만 등록한다. 놓으면 등록이 풀려 다른 앱이 그 키를 쓸 수 있다.
/// 캡처는 열려 있는 메뉴를 그대로 담아야 해서 버튼만으로는 시작할 수 없다.
final class GlobalHotKey {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var handlerRef: EventHandlerRef?
    private static var lastID: UInt32 = 0

    private let id: UInt32
    private let hotKey: HotKey
    private var hotKeyRef: EventHotKeyRef?

    init(_ hotKey: HotKey) {
        Self.lastID += 1
        id = Self.lastID
        self.hotKey = hotKey
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        Self.handlers[id] = nil
    }

    /// 등록 결과 OSStatus 를 돌려준다. 0 이면 등록됐다.
    func register(onPress: @escaping () -> Void) -> OSStatus {
        let installStatus = Self.installHandler()
        guard installStatus == noErr else { return installStatus }
        Self.handlers[id] = onPress
        let hotKeyID = EventHotKeyID(signature: OSType(0x4E4F4F4B), id: id)   // 'NOOK'
        return RegisterEventHotKey(UInt32(hotKey.keyCode), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    private var modifiers: UInt32 {
        UInt32((hotKey.control ? controlKey : 0) | (hotKey.option ? optionKey : 0)
            | (hotKey.shift ? shiftKey : 0) | (hotKey.command ? cmdKey : 0))
    }

    /// 받는 자리는 하나이고, 눌린 단축키의 번호로 동작을 찾는다.
    private static func installHandler() -> OSStatus {
        guard handlerRef == nil else { return noErr }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard status == noErr else { return status }
            GlobalHotKey.handlers[pressed.id]?()
            return noErr
        }, 1, &spec, nil, &handlerRef)
    }
}
