import Foundation

/// 셸과 모듈이 주고받는 신호 (#1488). 같은 로그인 세션의 아무 프로세스나 보내고 볼 수 있는 통로(DistributedNotificationCenter)라
/// 비밀 값 · 항목 이름을 싣지 않고, 받는 쪽은 화면을 열고 닫는 일만 한다. 금고를 여는 일은 언제나 Touch ID 가 지킨다.
public enum ModuleSignal: String, CaseIterable {
    // 셸 → 모듈
    /// 주 동작을 시작한다(Secrets 금고 윈도우 · 화면 캡처). 단축키와 시작 버튼이 보낸다.
    case open
    /// 자기 팝오버를 anchor 아래에 띄운다.
    case panel
    /// 팝오버를 닫는다.
    case closePanel = "close-panel"
    /// 모듈 설정을 연다.
    case settings
    /// 지금 상태를 알려 달라.
    case report
    /// 셸이 끝난다. 하던 일을 마치고 끝낸다.
    case quit

    // 모듈 → 셸
    /// 상태 한 줄(ModuleStatus). 시작했을 때 · 바뀌었을 때 · report 를 받았을 때.
    case status
    /// 팝오버가 닫혔다.
    case panelClosed = "panel-closed"
    /// 모듈의 팝오버에서 다른 탭을 골랐다. tab 에 탭 이름을 싣는다.
    case selectTab = "select-tab"
    /// 화면 캡처를 시작했다 · 끝냈다. 그동안 팝오버를 닫지 않는다(CaptureWatch).
    case captureBegan = "capture-began"
    case captureEnded = "capture-ended"

    public func name(_ module: Module) -> Notification.Name { Notification.Name("\(module.bundleID).\(rawValue)") }

    public func post(_ module: Module, _ info: [String: String] = [:]) {
        DistributedNotificationCenter.default().postNotificationName(name(module), object: nil, userInfo: info, deliverImmediately: true)
    }

    /// 앞에 있지 않은 앱에는 신호가 미뤄지므로 바로 받겠다고 적는다. 돌려받은 것을 놓으면 받지 않는다.
    public func observe(_ module: Module, _ handler: @escaping ([String: String]) -> Void) -> AnyObject {
        Observer(name: name(module), handler: handler)
    }

    private final class Observer: NSObject {
        private let handler: ([String: String]) -> Void

        init(name: Notification.Name, handler: @escaping ([String: String]) -> Void) {
            self.handler = handler
            super.init()
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(receive), name: name, object: nil,
                                                                suspensionBehavior: .deliverImmediately)
        }

        deinit { DistributedNotificationCenter.default().removeObserver(self) }

        @objc private func receive(_ notification: Notification) {
            handler(notification.userInfo as? [String: String] ?? [:])
        }
    }
}

/// 모듈이 셸에 알리는 상태 한 줄. 항목 이름 · 값은 싣지 않는다.
public struct ModuleStatus: Equatable {
    public enum Level: String { case ok, idle, attention }

    public let level: Level
    public let text: String

    public init(level: Level, text: String) {
        self.level = level
        self.text = text
    }

    public init?(_ info: [String: String]) {
        guard let level = info["level"].flatMap(Level.init), let text = info["text"], text.count <= 80 else { return nil }
        self.init(level: level, text: text)
    }

    public var info: [String: String] { ["level": level.rawValue, "text": text] }
}

/// 상단 바 아이콘의 화면 좌표. panel 신호에 싣는다.
public enum PanelAnchor {
    public static func info(_ rect: CGRect) -> [String: String] { ["anchor": NSStringFromRect(rect)] }

    public static func rect(_ info: [String: String]) -> CGRect? {
        guard let text = info["anchor"] else { return nil }
        let rect = NSRectFromString(text)
        return rect.width > 0 && rect.height > 0 ? rect : nil
    }
}

/// 팝오버 위쪽 탭: 홈과 설치된 모듈들.
public enum PanelTab: Equatable {
    case module(Module)
    case home

    public init?(_ info: [String: String]) {
        guard let id = info["tab"] else { return nil }
        if id == "home" { self = .home } else if let module = Module.named(id) { self = .module(module) } else { return nil }
    }

    public var info: [String: String] {
        switch self {
        case .module(let module): return ["tab": module.id]
        case .home: return ["tab": "home"]
        }
    }
}
