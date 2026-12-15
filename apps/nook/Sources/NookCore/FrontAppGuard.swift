/// 앞 앱 식별자. pid 와 번들 ID 가 모두 같아야 같은 앱이다.
public struct AppIdentity: Equatable {
    public let pid: Int32
    public let bundleID: String?

    public init(pid: Int32, bundleID: String?) {
        self.pid = pid
        self.bundleID = bundleID
    }
}

/// 앞 앱 대조 (ADR-0051 「앞 앱 대조」). 단축키부터 「입력」을 누르고 Nook 윈도우를 내리기까지 앞 앱이 바뀌면 타이핑하지 않는다 (#1507).
public enum FrontAppGuard {
    public static func allowsTyping(remembered: AppIdentity, current: AppIdentity?, own: AppIdentity) -> Bool {
        guard let current else { return false }
        guard !isOwn(remembered, own: own), !isOwn(current, own: own) else { return false }
        return current == remembered
    }

    static func isOwn(_ app: AppIdentity, own: AppIdentity) -> Bool {
        app.pid == own.pid || (app.bundleID != nil && app.bundleID == own.bundleID)
    }
}
