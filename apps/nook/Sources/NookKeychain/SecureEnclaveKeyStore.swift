import CryptoKit
import Foundation
import LocalAuthentication
import NookCore
import Security

/// Secure Enclave 의 보안 칩 키 (ADR-0053 「결정과 근거」, 실측 1 · 2 · 4).
/// 접근 제어는 「기기 안에서 키 사용」+「지금 등록된 지문 묶음」이다. 지문이 추가 · 삭제되면 키가 무효가 되고,
/// Mac 암호로 대신 여는 길이 없다. 키는 칩이 감싼 표현만 금고 머리에 두고 키체인에는 두지 않는다.
///
/// 키를 쓰기 전에 같은 LAContext 로 지문 확인을 먼저 받는다. 확인을 받은 뒤 키 사용이 실패하면 키가 무효인 것이고
/// (지문 목록 변경 · 다른 기기의 키), 확인 단계의 실패는 LAError 코드로 취소와 사용 불가를 나눈다.
/// 확인을 받은 컨텍스트로 키를 쓰므로 지문을 두 번 묻지 않는다.
public final class SecureEnclaveKeyStore: EnclaveKeyStore {
    private let reason: String

    public init(reason: String = "Nook 금고 열기") {
        self.reason = reason
    }

    public func makeKey() throws -> EnclaveKey {
        guard SecureEnclave.isAvailable else { throw EnclaveFailure.unavailable }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .biometryCurrentSet], &error) else {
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

    public func sharedSecret(keyData: Data, with peer: P256.KeyAgreement.PublicKey, reason: String?) throws -> SharedSecret {
        let context = LAContext()
        // 대체 버튼을 숨긴다. 이 정책은 대체 버튼을 눌러도 암호를 받지 않고 userFallback 으로 끝난다.
        context.localizedFallbackTitle = ""
        defer { context.invalidate() }
        if let failure = Self.authenticate(context, reason: reason ?? self.reason) { throw failure }
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: keyData, authenticationContext: context)
            return try key.sharedSecretFromKeyAgreement(with: peer)
        } catch {
            throw EnclaveFailure.invalidated
        }
    }

    /// 지문 확인을 끝까지 기다린다. 응답은 LocalAuthentication 의 비공개 큐에서 오므로 호출한 스레드를 막아도 교착하지 않는다.
    private static func authenticate(_ context: LAContext, reason: String) -> EnclaveFailure? {
        let done = DispatchSemaphore(value: 0)
        var failure: EnclaveFailure?
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, error in
            if !success { failure = classify((error as? LAError)?.code) }
            done.signal()
        }
        done.wait()
        return failure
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
