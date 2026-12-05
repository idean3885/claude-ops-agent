import AppKit
import Carbon
import CoreGraphics

/// 키 입력기. 문자를 키보드 이벤트에 실어 보낸다. 클립보드는 쓰지 않는다.
enum KeyTyper {
    enum Outcome: String {
        case typed
        case noAccessibility = "no-accessibility"
        case eventFailed = "event-failed"
    }

    static func type(_ segments: [Segment]) -> Outcome {
        guard Accessibility.isTrusted(prompt: true) else { return .noAccessibility }
        guard let source = CGEventSource(stateID: .hidSystemState) else { return .eventFailed }
        for segment in segments {
            switch segment {
            case .text(let text):
                for character in text {
                    guard post(character: character, source: source) else { return .eventFailed }
                }
            case .tab:
                guard post(virtualKey: CGKeyCode(kVK_Tab), source: source) else { return .eventFailed }
            }
        }
        return .typed
    }

    enum Segment {
        case text(String)
        case tab
    }

    private static func post(character: Character, source: CGEventSource) -> Bool {
        let units = Array(String(character).utf16)
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown) else { return false }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.post(tap: .cghidEventTap)
        }
        usleep(interKeyDelayMicroseconds)
        return true
    }

    private static func post(virtualKey: CGKeyCode, source: CGEventSource) -> Bool {
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: keyDown) else { return false }
            event.flags = []
            event.post(tap: .cghidEventTap)
        }
        usleep(interKeyDelayMicroseconds)
        return true
    }

    /// 받는 앱이 이벤트를 놓치지 않도록 글자 사이에 두는 간격.
    private static let interKeyDelayMicroseconds: useconds_t = 3_000
}
