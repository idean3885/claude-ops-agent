import CoreGraphics
import Foundation

/// 웹 로그인 화면에 한 번에 넣을 아이디와 암호 (#1575).
public struct LoginCredentials: Equatable {
    public let account: String
    public let password: String
    /// 항목의 입력 순서가 Enter 로 끝난다. 암호를 넣은 뒤에만 누른다.
    public let submits: Bool

    public init(account: String, password: String, submits: Bool) {
        self.account = account
        self.password = password
        self.submits = submits
    }
}

/// 값은 로그 · 오류 문구로 새지 않게 문자열로 바꿔도 가린다.
extension LoginCredentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "LoginCredentials(<masked>, submits: \(submits))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["login": description]) }
}

/// 웹 로그인 화면에서 아이디와 암호를 넣을 입력란을 정한다 (docs/design/secrets.md 「흐름」 단축키 입력, #1575).
/// 화면을 읽고 값을 쓰는 일은 앱이 한다. 여기서는 읽은 입력란 목록만 보고, 입력란에 있던 값은 받지 않는다.
public enum LoginFill {
    /// 화면 순서대로 읽은 입력란 하나. 쓸 수 없는 입력란(읽기 전용)은 목록에 넣지 않는다.
    public struct Field<Element> {
        public enum Kind: Equatable {
            /// 한 줄 글자 입력란.
            case text
            /// 비밀번호 입력란.
            case secure
            /// 아이디가 아닌 것이 분명한 입력란(검색 · 여러 줄).
            case other
        }

        public let element: Element
        public let kind: Kind
        public let isFocused: Bool
        public let frame: CGRect

        public init(element: Element, kind: Kind, isFocused: Bool, frame: CGRect) {
            self.element = element
            self.kind = kind
            self.isFocused = isFocused
            self.frame = frame
        }
    }

    public struct Plan<Element> {
        public let account: Element?
        public let password: Element?
    }

    /// 아이디 입력란의 아래쪽과 비밀번호 입력란의 위쪽 사이 상한. 이보다 멀면 머리말의 다른 입력란으로 본다.
    static let maxGap: CGFloat = 200
    /// 이보다 작은 입력란은 사람에게 보이지 않는 것으로 보고 넣지 않는다.
    static let minSide: CGFloat = 8

    /// 계정 하나와 암호 하나를 입력하는 로그인 항목만 대상이다. 다른 필드를 함께 입력하는 항목은 넣을 자리를 알 수 없어 타이핑한다.
    public static func credentials(of item: VaultItem, fields: [ResolvedField]) -> LoginCredentials? {
        guard let names = fieldNames(of: item),
              let account = fields.first(where: { $0.name == names.account }),
              let password = fields.first(where: { $0.name == names.password }) else { return nil }
        return LoginCredentials(account: account.value, password: password.value, submits: item.deliveryOrder.last == .enter)
    }

    public static func applies(to item: VaultItem) -> Bool {
        fieldNames(of: item) != nil
    }

    private static func fieldNames(of item: VaultItem) -> (account: String, password: String)? {
        guard item.credentialKind == .login else { return nil }
        var order = item.deliveryOrder
        if order.last == .enter { order.removeLast() }
        // 중간의 Enter 는 화면을 넘기는 순서를 사람이 정한 것이라 그대로 타이핑한다.
        guard !order.contains(.enter) else { return nil }
        let typed = order.compactMap { step -> VaultItem.Field? in
            guard case .field(let name) = step else { return nil }
            return item.field(named: name)
        }
        guard typed.count == 2, typed.allSatisfy({ !$0.isFile }),
              let account = typed.first(where: { $0.purpose == .account }),
              let password = typed.first(where: { $0.purpose == .password }) else { return nil }
        return (account.name, password.name)
    }

    /// 넣을 입력란. nil 이면 타이핑한다.
    /// - 비밀번호 입력란이 둘 이상이면 가입 · 비밀번호 변경 화면일 수 있어 정하지 않는다.
    /// - 비밀번호 입력란이 하나면 그 앞의 글자 입력란이 아이디다. 가까이에 없으면 커서가 있는 글자 입력란, 그것도 없으면 비밀번호만 넣는다.
    /// - 비밀번호 입력란이 없으면 아이디를 먼저 받는 화면으로 보고, 커서가 있는 글자 입력란에 아이디만 넣는다.
    public static func plan<Element>(_ fields: [Field<Element>]) -> Plan<Element>? {
        let shown = fields.filter { $0.frame.width >= minSide && $0.frame.height >= minSide }
        let secure = shown.indices.filter { shown[$0].kind == .secure }
        let focused = shown.first { $0.isFocused && $0.kind == .text }
        guard let index = secure.first else {
            return focused.map { Plan(account: $0.element, password: nil) }
        }
        guard secure.count == 1 else { return nil }
        let password = shown[index]
        let before = shown[..<index].last { $0.kind == .text }.flatMap { isNear($0.frame, password.frame) ? $0 : nil }
        return Plan(account: (before ?? focused)?.element, password: password.element)
    }

    /// 같은 줄에 있거나, 세로로 겹치는 자리에서 바로 위에 있다.
    private static func isNear(_ account: CGRect, _ password: CGRect) -> Bool {
        if account.minY < password.maxY, password.minY < account.maxY { return true }
        guard account.minX < password.maxX, password.minX < account.maxX else { return false }
        return password.minY >= account.maxY && password.minY - account.maxY <= maxGap
    }
}

/// 브라우저가 입력란 정보를 낼 때까지 기다린다 (#1575). 크롬은 요청을 받고 2초쯤 뒤에 내기 시작한다(실측).
/// 요청은 금고 윈도우를 열 때 보내므로, 항목을 찾는 동안 대부분 준비가 끝난다.
public struct FormSettle {
    /// 요청한 때부터 기다리는 상한.
    public static let warmUp: TimeInterval = 3.0
    /// 요청한 지 오래됐어도 읽어 보는 시간. 입력란이 하나도 없는 화면에서 이만큼 기다린다.
    public static let minimum: TimeInterval = 0.5
    /// 비밀번호 입력란 없이 입력란 수가 그대로여야 하는 시간. 화면을 읽는 도중이면 비밀번호 입력란이 뒤늦게 나온다.
    public static let stable: TimeInterval = 0.3
    public static let pollInterval: TimeInterval = 0.1

    private let deadline: TimeInterval
    private var count = 0
    private var since: TimeInterval

    public init(requestedAt: TimeInterval?, now: TimeInterval) {
        deadline = max((requestedAt ?? now - Self.warmUp) + Self.warmUp, now + Self.minimum)
        since = now
    }

    /// true 면 기다림이 끝났다. 무엇을 넣을지는 그때 다시 읽어 정한다.
    public mutating func isDone(now: TimeInterval, fieldCount: Int, hasSecure: Bool) -> Bool {
        if hasSecure || now >= deadline { return true }
        if fieldCount != count {
            count = fieldCount
            since = now
        }
        return count > 0 && now - since >= Self.stable
    }
}
