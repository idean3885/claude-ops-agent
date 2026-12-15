import AppKit
import Carbon
import CoreGraphics
import NookCore

/// 키 입력기. 문자를 키보드 이벤트에 실어 보낸다. 클립보드는 쓰지 않는다.
enum KeyTyper {
    enum Outcome: String {
        case typed
        case noAccessibility = "no-accessibility"
        case eventFailed = "event-failed"
    }

    static func type(_ steps: [TypingStep]) -> Outcome {
        guard Accessibility.isTrusted(prompt: true) else { return .noAccessibility }
        guard let source = CGEventSource(stateID: .hidSystemState) else { return .eventFailed }
        for step in steps {
            switch step {
            case .text(let text):
                for character in text {
                    guard post(character: character, source: source) else { return .eventFailed }
                }
            case .tab:
                guard post(virtualKey: CGKeyCode(kVK_Tab), source: source) else { return .eventFailed }
            case .enter:
                guard post(virtualKey: CGKeyCode(kVK_Return), source: source) else { return .eventFailed }
            }
        }
        return .typed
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

/// 타이핑 어댑터(NookCore)에 주입하는 키 입력기 (#1485). 결과는 종료 코드로 넘기고 단축키 입력이 Outcome 으로 되돌린다.
final class AppKeyTyper: KeyTyping {
    func type(_ steps: [TypingStep]) -> Int32 {
        KeyTyper.type(steps).exitCode
    }
}

extension KeyTyper.Outcome {
    var exitCode: Int32 {
        switch self {
        case .typed: return 0
        case .noAccessibility: return 1
        case .eventFailed: return 2
        }
    }

    init(exitCode: Int32) {
        switch exitCode {
        case 0: self = .typed
        case 1: self = .noAccessibility
        default: self = .eventFailed
        }
    }
}
