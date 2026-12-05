// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MenubarPasswords",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MenubarPasswords", targets: ["MenubarPasswords"]),
    ],
    targets: [
        .target(name: "PasswordsCore"),
        .target(name: "PasswordsKeychain", dependencies: ["PasswordsCore"]),
        .executableTarget(name: "MenubarPasswords", dependencies: ["PasswordsCore", "PasswordsKeychain"]),
        .testTarget(name: "PasswordsCoreTests", dependencies: ["PasswordsCore"]),
        .testTarget(name: "PasswordsKeychainTests", dependencies: ["PasswordsKeychain", "PasswordsCore"]),
    ]
)
