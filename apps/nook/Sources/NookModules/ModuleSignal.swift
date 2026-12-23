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
    /// 잰 점유율(MetricSample). Monitor 만 보낸다 (#1562).
    case metrics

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
    /// 알린 모듈이 지금 실행 중인 버전 (#1558). 설치 자리의 앱이 바뀌어도 떠 있는 동안은 시작할 때의 버전이다.
    public let version: AppVersion?

    public init(level: Level, text: String, version: AppVersion? = nil) {
        self.level = level
        self.text = text
        self.version = version
    }

    public init?(_ info: [String: String]) {
        guard let level = info["level"].flatMap(Level.init), let text = info["text"], text.count <= 80 else { return nil }
        self.init(level: level, text: text, version: info["version"].flatMap(AppVersion.init))
    }

    public var info: [String: String] {
        var info = ["level": level.rawValue, "text": text]
        info["version"] = version?.description
        return info
    }
}

/// 이 프로세스가 시작할 때의 앱 버전 (#1558). 처음 읽은 값을 그대로 쓴다. 모듈은 시작하자마자 상태를 알리며 읽는다.
public enum RunningApp {
    public static let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init)
}

/// 홈의 앱 줄에 보이는 버전 (#1558). 셸과 모듈은 한 묶음으로 배포되어 번호가 같아야 한다.
public struct ModuleVersionLine: Equatable {
    public let text: String
    /// Nook 과 다르거나, 버전을 알리지 않는 이전 앱이 떠 있다. 업데이트가 이 앱을 바꾸지 못한 것이다.
    public let isMismatch: Bool

    public static let mismatchHelp = "Nook 과 버전이 다릅니다. 이 앱을 제거한 뒤 다시 설치하세요"

    /// status 는 모듈이 알린 상태(떠 있지 않으면 nil), installed 는 설치 자리의 버전, shell 은 Nook 의 버전이다.
    public static func of(status: ModuleStatus?, installed: String?, shell: String?) -> ModuleVersionLine? {
        let known = status == nil ? installed.flatMap(AppVersion.init) : status?.version
        guard let shell = shell.flatMap(AppVersion.init) else { return known.map { .init(text: "버전 \($0)", isMismatch: false) } }
        if let known { return .init(text: "버전 \(known)", isMismatch: known != shell) }
        return status == nil ? nil : .init(text: "이전 버전", isMismatch: true)
    }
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
