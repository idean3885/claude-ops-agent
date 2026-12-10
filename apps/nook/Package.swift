// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Nook",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Nook", targets: ["Nook"]),
        // 에이전트용 명령줄 도구. 앱 실행 파일 Nook 과 대소문자만 다른 이름이 같은 빌드 폴더에 생기면
        // 대소문자를 무시하는 파일 시스템에서 부딪히므로 NookCLI 로 빌드하고 번들에 nook 으로 넣는다(build.sh).
        .executable(name: "NookCLI", targets: ["NookCLI"]),
    ],
    targets: [
        .target(name: "NookCore"),
        .target(name: "NookKeychain", dependencies: ["NookCore"]),
        .executableTarget(name: "Nook", dependencies: ["NookCore", "NookKeychain"]),
        .executableTarget(name: "NookCLI", dependencies: ["NookCore"]),
        .testTarget(name: "NookCoreTests", dependencies: ["NookCore"]),
        .testTarget(name: "NookKeychainTests", dependencies: ["NookKeychain", "NookCore"]),
    ]
)
