import Foundation

/// Nook 에 더할 수 있는 모듈 하나 (#1488). 모듈은 각자 별도 앱 · 별도 프로세스이고 macOS 권한도 자기 것만 받는다.
/// 모듈을 늘릴 때 고치는 자리는 여기(목록)와 그 모듈의 빌드 대상 · 번들 정보뿐이다. 셸의 화면 · 단축키 · 설치 스크립트는 이 목록을 읽는다.
public struct Module: Equatable, Codable, Identifiable {
    public let id: String
    /// 화면에 보이는 이름. 탭과 모듈 목록에 쓴다.
    public let name: String
    /// 무엇을 하는지 한 줄.
    public let summary: String
    /// 탭 · 목록의 시스템 기호 이름.
    public let symbol: String
    public let bundleID: String
    /// 실행 파일(SwiftPM 제품) 이름.
    public let executable: String
    /// 설치했을 때의 앱 이름(확장자 포함). macOS 권한 목록에 이 이름이 보인다.
    public let appName: String
    /// 사람이 켜야 하는 macOS 권한. 설치 화면에 미리 보인다. 필요 없으면 nil 이다.
    public let permission: String?
    /// 주 동작의 전역 단축키. 주 동작이 없는 앱(Monitor)은 nil 이다 (#1562).
    public let hotKey: HotKey?
    /// 자기 팝오버(상단 바 아이콘 아래 화면)를 직접 그린다. 아니면 셸이 이름 · 설명 · 상태 · 단축키 · 시작 버튼을 보인다.
    /// 지금은 어느 모듈도 그리지 않는다: 주 동작은 단축키와 자기 윈도우에 있고, 팝오버는 셸의 같은 틀이다 (#1552).
    public let drawsPanel: Bool
    /// 시작 버튼 글자(셸이 그리는 화면에서 쓴다). 모든 앱 화면은 시작 버튼 옆에 설정 톱니바퀴를 두고, 누르면 셸이 settings 신호를 보낸다.
    /// 단축키도 모든 앱이 화면에서 바꿀 수 있다 (#1552). 주 동작이 없는 앱은 nil 이고, 단축키 · 시작 버튼 · 톱니바퀴가 없다 (#1562).
    public let openTitle: String?
    /// launchd 가 띄운다. 아니면 셸이 시작할 때 띄운다.
    public let launchedByAgent: Bool
    /// 화면 코드가 없고, 셸이 필요한 동안만 띄운다(OnDemandApp, #1562). 설치 명령은 띄우지 않는다.
    public let onDemand: Bool

    /// 금고. 이전의 Nook 앱이 이 모듈이다. 번들 ID 를 물려받아 손쉬운 사용 권한과 보안 칩 키를 그대로 쓴다.
    public static let secrets = Module(
        id: "secrets", name: "Secrets", summary: "금고의 자격 증명을 대상의 입력란에 넣습니다", symbol: "key.horizontal",
        bundleID: "io.github.idean3885.nook", executable: "NookSecrets", appName: "Nook Secrets.app", permission: "손쉬운 사용",
        hotKey: HotKey(keyCode: 0x25, control: true, option: true, command: true, key: "L"), drawsPanel: false, openTitle: "금고 열기",
        launchedByAgent: true, onDemand: false)

    /// 화면 캡처.
    public static let capture = Module(
        id: "capture", name: "Capture", summary: "화면 영역을 골라 표시하고 복사 · 저장 · 고정합니다", symbol: "camera.viewfinder",
        bundleID: "io.github.idean3885.nook.capture", executable: "NookCapture", appName: "Nook Capture.app", permission: "화면 및 시스템 오디오 녹음",
        // 맥 키보드의 기본 설정에서는 fn 을 함께 눌러야 F1 이 들어온다.
        hotKey: HotKey(keyCode: 0x7A, key: "fn F1"), drawsPanel: false, openTitle: "화면 캡처", launchedByAgent: false,
        onDemand: false)

    /// CPU · 메모리 점유율. 메뉴 막대의 Nook 아이콘 옆에 보이는 것이 전부라 주 동작이 없다 (#1562).
    public static let monitor = Module(
        id: "monitor", name: "Monitor", summary: "CPU · 메모리 점유율을 메뉴 막대에 보입니다", symbol: "waveform.path.ecg",
        bundleID: "io.github.idean3885.nook.monitor", executable: "NookMonitor", appName: "Nook Monitor.app", permission: nil,
        hotKey: nil, drawsPanel: false, openTitle: nil, launchedByAgent: false, onDemand: true)

    /// launchd 가 띄우는 모듈의 서비스 이름(LaunchAgent 의 MachServices). 이 서비스를 부르면 launchd 가 모듈을 띄운다.
    public var agentService: String? { launchedByAgent ? bundleID + ".agent" : nil }

    /// 화면에 보이는 순서.
    public static let all = [secrets, capture, monitor]

    public static func named(_ id: String) -> Module? { all.first { $0.id == id } }
}

/// 전역 단축키 하나. 셸이 설치된 모듈의 것만 등록하고, 눌리면 그 모듈에 open 신호를 보낸다.
public struct HotKey: Equatable, Codable {
    /// 키 자리 번호(Carbon 가상 키 코드).
    public let keyCode: Int
    public let control: Bool
    public let option: Bool
    public let shift: Bool
    public let command: Bool
    /// 화면에 보이는 키 이름.
    public let key: String

    public init(keyCode: Int, control: Bool = false, option: Bool = false, shift: Bool = false, command: Bool = false, key: String) {
        self.keyCode = keyCode
        self.control = control
        self.option = option
        self.shift = shift
        self.command = command
        self.key = key
    }

    public var label: String { HotKeyLabel.text(control: control, option: option, shift: shift, command: command, key: key) }
}

/// 셸과 모듈의 파일 자리.
public enum NookPaths {
    public static let shellBundleID = "io.github.idean3885.nook.shell"

    public static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Nook")
    }

    /// 설치된 모듈의 앱 자리. Nook 번들 밖이어야 macOS 권한이 모듈 이름으로 올라간다(실측 2026-12-16, macOS 26.5.1).
    public static func app(_ module: Module, in support: URL = support) -> URL { support.appendingPathComponent(module.appName) }
}

/// 설치된 모듈. 앱이 설치 자리에 있으면 설치된 것이다. 따로 적어 두는 목록은 없다.
public struct InstalledModules {
    private let support: URL

    public init(support: URL = NookPaths.support) { self.support = support }

    public var all: [Module] { Module.all.filter(contains) }

    public func contains(_ module: Module) -> Bool {
        FileManager.default.fileExists(atPath: NookPaths.app(module, in: support).appendingPathComponent("Contents/Info.plist").path)
    }
}
