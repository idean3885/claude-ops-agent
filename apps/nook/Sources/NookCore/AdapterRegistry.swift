import CryptoKit
import Foundation
import Security

/// 어댑터 등록표의 한 줄 (ADR-0053 「도메인」 어댑터 등록표, docs/design/secrets.md 「흐름」 어댑터 등록, #1485).
/// 어댑터마다 식별자 · 표시 이름 · 실행 파일 고정값을 둔다. 앱에 든 어댑터와 사람이 등록한 프로그램의 차이는 고정 수단 하나뿐이다.
public struct AdapterRegistration: Codable, Equatable {
    public let kind: AdapterKind
    public var displayName: String
    public var pin: ExecutablePin
    /// 사람이 등록한 프로그램의 동작과 읽기 · 쓰기 표시. 표시 없는 동작 · 목록 밖 동작은 쓰기로 본다. 앱에 든 어댑터는 비어 있다.
    public var actions: [RegisteredAction]

    public init(kind: AdapterKind, displayName: String, pin: ExecutablePin, actions: [RegisteredAction] = []) {
        self.kind = kind
        self.displayName = displayName
        self.pin = pin
        self.actions = actions
    }

    /// 처음부터 등록된 어댑터. 앱 서명으로 고정하고, 앱이 부르는 시스템 실행 파일은 Apple 서명 요건으로 본다.
    /// OS 업데이트로 시스템 실행 파일의 해시가 바뀌어도 Apple 서명이면 막지 않는다.
    public static let builtins: [AdapterRegistration] = [
        AdapterRegistration(kind: .typing, displayName: "타이핑", pin: .appSignature(executables: [])),
        AdapterRegistration(kind: .ssh, displayName: "SSH", pin: .appSignature(executables: [SSHAdapter.defaultExecutable])),
        AdapterRegistration(kind: .api, displayName: "API 통신", pin: .appSignature(executables: [APIAdapter.defaultExecutable])),
    ]

    public var isBuiltin: Bool { Self.builtins.contains { $0.kind == kind } }

    /// 동작의 읽기 · 쓰기 표시. 표시가 없거나 목록에 없으면 쓰기다(보수적).
    public func access(of action: String) -> Access {
        actions.first { $0.name == action }?.access ?? .write
    }

    /// 지금 파일이 고정값과 같다. 설정의 어댑터 섹션이 「다시 확인」을 보일지 정한다 (#1485).
    public func isCurrent(with verifier: ExecutableVerifying) -> Bool {
        (try? verify(with: verifier)) != nil
    }

    /// 지금 파일이 고정값과 같은지 본다. 다르면 실행하지 않는다.
    func verify(with verifier: ExecutableVerifying) throws {
        switch pin {
        case .appSignature(let executables):
            guard executables.allSatisfy(verifier.isAppleSigned) else { throw AdapterRejection.needsReconfirmation(kind) }
        case .sha256(let path, let digest):
            guard let current = try? verifier.sha256(ofFileAt: path), current == digest else {
                throw AdapterRejection.needsReconfirmation(kind)
            }
        }
    }
}

/// 실행 파일 고정 수단.
public enum ExecutablePin: Codable, Equatable {
    /// 앱에 든 코드. executables 는 그 코드가 부르는 시스템 실행 파일이고 Apple 서명 요건(`anchor apple`)으로 본다.
    case appSignature(executables: [String])
    /// 사람이 등록한 프로그램. 절대 경로와 내용의 SHA-256(16진수 소문자)이다.
    case sha256(path: String, digest: String)
}

/// 등록한 프로그램의 동작 하나. access 가 nil 이면 표시가 없는 것이고 쓰기로 본다.
public struct RegisteredAction: Codable, Equatable {
    public var name: String
    public var access: Access?

    public init(name: String, access: Access?) {
        self.name = name
        self.access = access
    }
}

/// 실행 파일을 확인하는 자리. 앱은 SystemExecutableVerifier 를, 테스트는 가짜를 쓴다.
public protocol ExecutableVerifying {
    func sha256(ofFileAt path: String) throws -> String
    func isAppleSigned(_ path: String) -> Bool
}

/// 파일 내용의 SHA-256 과 코드 서명 검사(SecStaticCodeCheckValidity, `anchor apple`)로 확인한다.
public struct SystemExecutableVerifier: ExecutableVerifying {
    public init() {}

    public func sha256(ofFileAt path: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public func isAppleSigned(_ path: String) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else {
            return false
        }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess, let requirement else {
            return false
        }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess
    }
}

extension VaultContents {
    /// 어댑터 등록표: 앱에 든 어댑터 + 사람이 등록한 프로그램. 앱에 든 줄은 앱 코드가 원천이라 금고에는 등록한 프로그램만 둔다.
    public var adapterRegistry: [AdapterRegistration] {
        AdapterRegistration.builtins + registeredPrograms
    }

    public enum AdapterRegistrationRejection: Error, Equatable {
        /// 식별자가 비었거나 [a-z0-9-] 밖 글자가 있다.
        case invalidKind
        /// 앱에 든 어댑터 · 이미 등록한 식별자다.
        case duplicateKind
        case emptyName
        /// 실행 파일이 절대 경로가 아니다.
        case relativePath
        /// 실행 파일을 읽지 못했다.
        case unreadable
        /// 사람이 Touch ID 로 확인하지 않았다.
        case notApproved
        /// 등록한 프로그램이 아니다.
        case unknownProgram
    }

    /// 사람이 고른 실행 파일을 등록한다 (docs/design/secrets.md 「흐름」 어댑터 등록). approve 는 Touch ID 확인이고, 거절이면 등록하지 않는다.
    @discardableResult
    public mutating func registerProgram(kind: AdapterKind, displayName: String, path: String, actions: [RegisteredAction],
                                         verifier: ExecutableVerifying, approve: (String) -> Bool) throws -> AdapterRegistration {
        guard !kind.rawValue.isEmpty,
              kind.rawValue.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-").contains($0) })
        else { throw AdapterRegistrationRejection.invalidKind }
        guard !adapterRegistry.contains(where: { $0.kind == kind }) else { throw AdapterRegistrationRejection.duplicateKind }
        let name = displayName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw AdapterRegistrationRejection.emptyName }
        guard path.hasPrefix("/") else { throw AdapterRegistrationRejection.relativePath }
        guard let digest = try? verifier.sha256(ofFileAt: path) else { throw AdapterRegistrationRejection.unreadable }
        guard approve("어댑터 등록: \(name) · \(path)") else { throw AdapterRegistrationRejection.notApproved }
        let registration = AdapterRegistration(kind: kind, displayName: name, pin: .sha256(path: path, digest: digest), actions: actions)
        registeredPrograms.append(registration)
        return registration
    }

    /// 고정한 실행 파일이 바뀐 프로그램을 사람이 다시 확인해 새 해시로 고정한다. approve 거절이면 그대로 둔다.
    public mutating func reconfirmProgram(_ kind: AdapterKind, verifier: ExecutableVerifying, approve: (String) -> Bool) throws {
        guard let index = registeredPrograms.firstIndex(where: { $0.kind == kind }),
              case .sha256(let path, _) = registeredPrograms[index].pin else { throw AdapterRegistrationRejection.unknownProgram }
        guard let digest = try? verifier.sha256(ofFileAt: path) else { throw AdapterRegistrationRejection.unreadable }
        guard approve("어댑터 다시 확인: \(registeredPrograms[index].displayName) · \(path)") else {
            throw AdapterRegistrationRejection.notApproved
        }
        registeredPrograms[index].pin = .sha256(path: path, digest: digest)
    }
}
