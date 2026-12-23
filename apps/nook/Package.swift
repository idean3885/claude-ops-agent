// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Nook",
    platforms: [.macOS(.v13)],
    products: [
        // 셸: 상단 바 · 팝오버 탭 · 단축키 · 모듈 설치/제거 · 업데이트. 금고 · 화면 녹화 코드를 싣지 않는다 (#1488).
        .executable(name: "NookShell", targets: ["NookShell"]),
        // 모듈. 각자 별도 앱으로 설치한다. 목록은 NookModules/Module.swift 다.
        .executable(name: "NookSecrets", targets: ["NookSecrets"]),
        .executable(name: "NookCapture", targets: ["NookCapture"]),
        .executable(name: "NookMonitor", targets: ["NookMonitor"]),
        // 에이전트용 명령줄 도구. Secrets 번들에 nook 으로 넣는다(build.sh).
        .executable(name: "NookCLI", targets: ["NookCLI"]),
        // 빌드 때 앱 아이콘과 모듈 목록 파일을 만드는 도구. 번들에 넣지 않는다.
        .executable(name: "NookAssets", targets: ["NookAssets"]),
    ],
    targets: [
        // 공용. 금고 코드(NookCore)와 떨어뜨려 셸과 캡처가 금고를 싣지 않게 한다 (#1488).
        .target(name: "NookDesign"),
        .target(name: "NookModules"),
        .target(name: "NookUI", dependencies: ["NookDesign", "NookModules"]),
        // 셸
        .executableTarget(name: "NookShell", dependencies: ["NookModules", "NookUI"]),
        // Secrets 모듈
        .target(name: "NookCore"),
        .target(name: "NookKeychain", dependencies: ["NookCore"]),
        .executableTarget(name: "NookSecrets", dependencies: ["NookCore", "NookDesign", "NookKeychain", "NookModules", "NookUI"]),
        .executableTarget(name: "NookCLI", dependencies: ["NookCore"]),
        // Capture 모듈
        .target(name: "NookCaptureKit", dependencies: ["NookDesign", "NookModules", "NookUI"]),
        .executableTarget(name: "NookCapture", dependencies: ["NookCaptureKit", "NookModules"]),
        // Monitor 모듈
        .target(name: "NookMonitorKit", dependencies: ["NookModules"]),
        .executableTarget(name: "NookMonitor", dependencies: ["NookMonitorKit", "NookModules"]),
        // 빌드 도구
        .executableTarget(name: "NookAssets", dependencies: ["NookModules"]),
        .testTarget(name: "NookUITests", dependencies: ["NookUI"]),
        .testTarget(name: "NookModulesTests", dependencies: ["NookModules"]),
        .testTarget(name: "NookCaptureKitTests", dependencies: ["NookCaptureKit"]),
        .testTarget(name: "NookMonitorKitTests", dependencies: ["NookMonitorKit"]),
        .testTarget(name: "NookCoreTests", dependencies: ["NookCore", "NookModules"]),
        .testTarget(name: "NookKeychainTests", dependencies: ["NookKeychain", "NookCore"]),
    ]
)
