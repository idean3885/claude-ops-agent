import AppKit
import NookCore

/// 앞 앱의 웹 화면에서 입력란을 찾아 값을 넣는다 (#1575). 입력란의 역할 · 자리 · 커서만 읽고, 들어 있던 값은 읽지 않는다.
enum WebForm {
    typealias Field = LoginFill.Field<AXUIElement>

    /// 지금 윈도우의 웹 화면에 있는 입력란을 화면 순서대로 읽는다. 상한 안에 다 읽지 못하면 nil 이다(일부만 보고 정하지 않는다).
    static func fields(of pid: pid_t) -> [Field]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeoutSeconds)
        guard let focused = attribute(kAXFocusedWindowAttribute, of: app), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return [] }
        let deadline = ProcessInfo.processInfo.systemUptime + readTimeoutSeconds
        var found: [Field] = []
        var pending: [(element: AXUIElement, inWeb: Bool)] = [(focused as! AXUIElement, false)]
        while let next = pending.popLast() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            AXUIElementSetMessagingTimeout(next.element, messagingTimeoutSeconds)
            let role = attribute(kAXRoleAttribute, of: next.element) as? String
            let inWeb = next.inWeb || role == "AXWebArea"
            if inWeb, let role, inputRoles.contains(role) {
                if let field = field(next.element, role: role) { found.append(field) }
                continue
            }
            let children = attribute(kAXChildrenAttribute, of: next.element) as? [AXUIElement] ?? []
            pending.append(contentsOf: children.reversed().map { ($0, inWeb) })
        }
        return found
    }

    static func setValue(_ text: String, of element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString) == .success
    }

    static func focus(_ element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    private static func field(_ element: AXUIElement, role: String) -> Field? {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue else { return nil }
        let subrole = attribute(kAXSubroleAttribute, of: element) as? String
        let kind: Field.Kind
        switch (role, subrole) {
        case (_, kAXSecureTextFieldSubrole): kind = .secure
        case (kAXTextAreaRole, _), (_, kAXSearchFieldSubrole): kind = .other
        default: kind = .text
        }
        return Field(element: element, kind: kind, isFocused: attribute(kAXFocusedAttribute, of: element) as? Bool ?? false,
                     frame: frame(of: element))
    }

    private static func frame(of element: AXUIElement) -> CGRect {
        var rect = CGRect.zero
        guard let value = attribute("AXFrame", of: element), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return .zero }
        return rect
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static let inputRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
    private static let messagingTimeoutSeconds: Float = 0.2
    private static let readTimeoutSeconds: TimeInterval = 1.0
}

/// 브라우저에 입력란 정보를 내 달라고 요청한다 (#1575). 크롬 계열은 요청이 없으면 웹 화면의 입력란을 내지 않는다.
/// 요청해 둔 동안 브라우저가 화면 정보를 계속 만들므로, 금고 윈도우가 열려 있는 동안만 켠다.
final class WebFormRequest {
    private(set) var requestedAt: TimeInterval?
    private var pid: pid_t?
    private static let attribute = "AXEnhancedUserInterface" as CFString

    /// 웹 브라우저(https 주소를 여는 앱)에만 보낸다. 이미 켜져 있으면(화면 읽기 프로그램) 건드리지 않고 끄지도 않는다.
    func turnOn(for app: NSRunningApplication) {
        guard app.processIdentifier != pid else { return }
        turnOff()
        guard Self.isBrowser(app) else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.2)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, Self.attribute, &value) == .success, value as? Bool == true { return }
        // 크롬은 요청을 받고도 실패로 답한다(실측). 결과는 입력란을 읽어 본다.
        AXUIElementSetAttributeValue(element, Self.attribute, kCFBooleanTrue)
        pid = app.processIdentifier
        requestedAt = ProcessInfo.processInfo.systemUptime
    }

    func turnOff() {
        guard let pid else { return }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.2)
        AXUIElementSetAttributeValue(element, Self.attribute, kCFBooleanFalse)
        self.pid = nil
        requestedAt = nil
    }

    static func isBrowser(_ app: NSRunningApplication) -> Bool {
        guard let bundleID = app.bundleIdentifier, let web = URL(string: "https://example.com") else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen: web).contains { Bundle(url: $0)?.bundleIdentifier == bundleID }
    }
}
