import AppKit
import Carbon
import CoreGraphics
import NookCore

/// 키 입력기. 문자를 키보드 이벤트에 실어 보낸다. 파일 키만 클립보드에 잠깐 올려 ⌘V 로 붙여 넣는다 (#1544).
enum KeyTyper {
    enum Outcome: String {
        case typed
        case noAccessibility = "no-accessibility"
        case eventFailed = "event-failed"
        case focusStuck = "focus-stuck"
    }

    static func type(_ steps: [TypingStep]) -> Outcome {
        guard Accessibility.isTrusted(prompt: true) else { return .noAccessibility }
        guard let source = CGEventSource(stateID: .hidSystemState) else { return .eventFailed }
        let app = NSWorkspace.shared.frontmostApplication.map { AXUIElementCreateApplication($0.processIdentifier) }
        if let app { AXUIElementSetMessagingTimeout(app, focusReadTimeoutSeconds) }
        let outcome = TypingSequence.run(steps, send: { post($0, source: source) }, focus: { focus(in: app) },
                                         wait: { usleep(useconds_t($0 * 1_000_000)) })
        switch outcome {
        case .typed: return .typed
        case .eventFailed: return .eventFailed
        case .focusStuck: return .focusStuck
        }
    }

    /// 웹 로그인 화면의 입력란에 아이디와 암호를 한 번에 넣는다 (#1575). 커서가 어디 있든 같다. 넣을 자리를 정하지 못하면 nil 이고 아무것도 바꾸지 않는다.
    /// 값을 받지 않는 입력란은 커서를 옮겨 타이핑한다. 로그인 버튼은 누르지 않는다.
    static func fill(_ login: LoginCredentials) -> Outcome? {
        guard Accessibility.isTrusted(prompt: false), let source = CGEventSource(stateID: .hidSystemState),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let fields = WebForm.fields(of: pid), let plan = LoginFill.plan(fields) else { return nil }
        for (element, text) in [(plan.account, login.account), (plan.password, login.password)] {
            guard let element, !WebForm.setValue(text, of: element) else { continue }
            guard WebForm.focus(element) else { return .focusStuck }
            usleep(focusSettleMicroseconds)
            guard post(.text(text), source: source) else { return .eventFailed }
        }
        // 커서를 마지막에 넣은 입력란에 두어, 사람이 Enter 로 이어서 로그인할 수 있게 한다.
        guard let last = plan.password ?? plan.account else { return nil }
        let focused = WebForm.focus(last)
        guard login.submits, plan.password != nil, focused else { return .typed }
        usleep(focusSettleMicroseconds)
        return post(.enter, source: source) ? .typed : .eventFailed
    }

    /// 대상 앱이 스스로 활성 상태이고 커서가 입력란에 있다고 답하는지 (FrontSettle). 이 답은 대상 앱의 화면 처리 순서에서 나와,
    /// 시스템이 먼저 알리는 「앞에 왔다」와 달리 앱이 실제로 활성이 된 뒤에 참이 된다. 칸의 값은 읽지 않는다.
    static func isReady(_ pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, readyReadTimeoutSeconds)
        return FrontSettle.isReady(active: { attribute(kAXFrontmostAttribute, of: app) as? Bool },
                                   hasWindow: { attribute(kAXFocusedWindowAttribute, of: app) != nil },
                                   focus: { focus(in: app, timeout: readyReadTimeoutSeconds) })
    }

    private static func post(_ step: TypingStep, source: CGEventSource) -> Bool {
        switch step {
        case .text(let text): return text.allSatisfy { post(character: $0, source: source) }
        case .paste:
            SecretClipboard.placeForPaste(step)
            return post(virtualKey: CGKeyCode(kVK_ANSI_V), source: source, flags: .maskCommand)
        case .tab: return post(virtualKey: CGKeyCode(kVK_Tab), source: source)
        case .enter: return post(virtualKey: CGKeyCode(kVK_Return), source: source)
        }
    }

    /// 앞 앱에서 커서가 있는 자리 (#1509). 역할이 텍스트 입력란일 때만 칸으로 본다. 칸의 값은 읽지 않는다.
    private static func focus(in app: AXUIElement?, timeout: Float = focusReadTimeoutSeconds) -> TypingSequence.Focus<AXUIElement> {
        guard let app, let focused = attribute(kAXFocusedUIElementAttribute, of: app),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .unknown }
        let element = focused as! AXUIElement
        // 상한은 요소마다 따로다. 앱 요소에 건 것이 커서 요소에 이어지지 않는다.
        AXUIElementSetMessagingTimeout(element, timeout)
        guard let role = attribute(kAXRoleAttribute, of: element) as? String, fieldRoles.contains(role) else { return .unknown }
        return .field(element)
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static let fieldRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
    /// 응답이 없는 앱에서 커서 자리를 읽다 오래 기다리지 않게 두는 상한.
    private static let focusReadTimeoutSeconds: Float = 0.2
    private static let readyReadTimeoutSeconds: Float = 0.05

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

    private static func post(virtualKey: CGKeyCode, source: CGEventSource, flags: CGEventFlags = []) -> Bool {
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: keyDown) else { return false }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
        usleep(interKeyDelayMicroseconds)
        return true
    }

    /// 커서를 옮긴 뒤 키를 보내기 전에 두는 간격.
    private static let focusSettleMicroseconds: useconds_t = 100_000

    /// 받는 앱이 이벤트를 놓치지 않도록 글자 사이에 두는 간격.
    private static let interKeyDelayMicroseconds: useconds_t = 3_000
}

/// 타이핑 어댑터(NookCore)에 주입하는 키 입력기 (#1485). 결과는 종료 코드로 넘기고 단축키 입력이 Outcome 으로 되돌린다.
final class AppKeyTyper: KeyTyping {
    func type(_ steps: [TypingStep]) -> Int32 {
        KeyTyper.type(steps).exitCode
    }

    func fill(_ login: LoginCredentials) -> Int32? {
        KeyTyper.fill(login)?.exitCode
    }
}

extension KeyTyper.Outcome {
    var exitCode: Int32 {
        switch self {
        case .typed: return 0
        case .noAccessibility: return 1
        case .eventFailed: return 2
        case .focusStuck: return 3
        }
    }

    init(exitCode: Int32) {
        switch exitCode {
        case 0: self = .typed
        case 1: self = .noAccessibility
        case 3: self = .focusStuck
        default: self = .eventFailed
        }
    }
}
