import CryptoKit
import Foundation
import LocalAuthentication
import NookCore
import Security

/// Secure Enclave 의 보안 칩 키 (ADR-0053 「결정과 근거」, 실측 1 · 2 · 4, ADR-0061).
/// 접근 제어는 「기기 안에서 키 사용」+ 인증 방식이다.
/// - Touch ID 또는 Mac 암호(기본): 「사용자 확인」(userPresence). 지문을 바꿔도 키가 유지된다.
/// - Touch ID 만: 「지금 등록된 지문 묶음」. 지문이 추가 · 삭제되면 키가 무효가 되고, Mac 암호로 대신 여는 길이 없다.
/// 키는 칩이 감싼 표현만 금고 머리에 두고 키체인에는 두지 않는다.
///
/// 키를 쓰기 전에 같은 LAContext 로 그 방식의 확인을 먼저 받는다. 확인을 받은 뒤 키 사용이 실패하면 키가 무효인 것이고
/// (지문 목록 변경 · 다른 기기의 키), 확인 단계의 실패는 LAError 코드로 취소와 사용 불가를 나눈다.
/// 확인을 받은 컨텍스트로 키를 쓰므로 두 번 묻지 않는다.
public final class SecureEnclaveKeyStore: EnclaveKeyStore {
    private let reason: String

    public init(reason: String = "Nook 금고 열기") {
        self.reason = reason
    }

    static func flags(_ policy: UnlockPolicy) -> SecAccessControlCreateFlags {
        switch policy {
        case .touchIDOrPassword: return [.privateKeyUsage, .userPresence]
        case .touchIDOnly: return [.privateKeyUsage, .biometryCurrentSet]
        }
    }

    static func evaluation(_ policy: UnlockPolicy) -> LAPolicy {
        switch policy {
        case .touchIDOrPassword: return .deviceOwnerAuthentication
        case .touchIDOnly: return .deviceOwnerAuthenticationWithBiometrics
        }
    }

    public func makeKey(policy: UnlockPolicy) throws -> EnclaveKey {
        guard SecureEnclave.isAvailable else { throw EnclaveFailure.unavailable }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           Self.flags(policy), &error) else {
            error?.release()
            throw EnclaveFailure.unavailable
        }
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            return EnclaveKey(keyData: key.dataRepresentation, publicKey: key.publicKey)
        } catch {
            throw EnclaveFailure.unavailable
        }
    }

    public func sharedSecret(keyData: Data, with peer: P256.KeyAgreement.PublicKey, policy: UnlockPolicy,
                             reason: String?) throws -> SharedSecret {
        let context = LAContext()
        // Touch ID 만: 대체 버튼을 숨긴다. 이 정책은 대체 버튼을 눌러도 암호를 받지 않고 userFallback 으로 끝난다.
        // Touch ID 또는 Mac 암호: 시스템의 「암호 사용」 버튼을 그대로 둔다.
        if policy == .touchIDOnly { context.localizedFallbackTitle = "" }
        defer { context.invalidate() }
        // Touch ID 만으로 쓰는 키는 Touch ID 를 지금 쓸 수 있는지 먼저 본다. 덮개를 닫으면 macOS 가 대화상자 없이 취소(-4)로 끝내,
        // 사람이 누른 취소와 구분할 수 없다(실측 2026-12-21, macOS 26.5.1: canEvaluatePolicy 가 대화상자 없이 -4 를 돌려준다).
        if policy == .touchIDOnly {
            var unavailable: NSError?
            if !context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &unavailable) {
                throw EnclaveFailure.touchIDUnavailable(Self.block((unavailable as? LAError)?.code))
            }
        }
        if let failure = Self.authenticate(context, policy: Self.evaluation(policy), reason: reason ?? self.reason) { throw failure }
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: keyData, authenticationContext: context)
            return try key.sharedSecretFromKeyAgreement(with: peer)
        } catch {
            throw EnclaveFailure.invalidated
        }
    }

    /// 확인을 끝까지 기다린다. 응답은 LocalAuthentication 의 비공개 큐에서 오므로 호출한 스레드를 막아도 교착하지 않는다.
    private static func authenticate(_ context: LAContext, policy: LAPolicy, reason: String) -> EnclaveFailure? {
        let done = DispatchSemaphore(value: 0)
        var failure: EnclaveFailure?
        context.evaluatePolicy(policy, localizedReason: reason) { success, error in
            if !success { failure = classify((error as? LAError)?.code) }
            done.signal()
        }
        done.wait()
        return failure
    }

    /// Touch ID 를 지금 쓸 수 없는 사유. 덮개를 닫은 것은 따로 된 코드가 없어(실측 -4) 나머지로 본다 (#1558).
    static func block(_ code: LAError.Code?) -> TouchIDBlock {
        switch code {
        case .biometryLockout?: return .lockedOut
        case .biometryNotEnrolled?: return .notEnrolled
        default: return .notReachable
        }
    }

    /// 지문 확인 단계의 실패를 나눈다. 취소류는 잠긴 채 다음 동작에서 다시 묻고, 나머지는 지문을 쓸 수 없는 상태다.
    static func classify(_ code: LAError.Code?) -> EnclaveFailure {
        switch code {
        case .userCancel?, .appCancel?, .systemCancel?, .userFallback?, .authenticationFailed?:
            return .cancelled
        default:
            return .unavailable
        }
    }
}
