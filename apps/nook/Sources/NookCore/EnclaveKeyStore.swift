import CryptoKit
import Foundation

/// 보안 칩 키 (ADR-0053 「도메인」 보안 칩 키). Secure Enclave 의 P-256 키 합의 키이고,
/// 접근 제어가 「기기 안에서 키 사용」+「지금 등록된 지문 묶음」이다. 키 자체는 칩 밖으로 나오지 않고
/// 칩이 감싼 표현(keyData)만 금고 머리에 둔다.
public struct EnclaveKey {
    public let keyData: Data
    public let publicKey: P256.KeyAgreement.PublicKey

    public init(keyData: Data, publicKey: P256.KeyAgreement.PublicKey) {
        self.keyData = keyData
        self.publicKey = publicKey
    }
}

/// 보안 칩 키를 만들고 쓰는 자리. 앱은 Secure Enclave 구현을, 테스트는 메모리 안 가짜를 쓴다.
public protocol EnclaveKeyStore {
    /// 새 키를 만든다. 감쌀 때는 공개 키만 쓰므로 지문을 묻지 않는다.
    func makeKey() throws -> EnclaveKey
    /// 저장해 둔 키로 상대 공개 키와 공유 비밀을 만든다. 여기서 지문을 묻는다.
    /// reason 은 지문 확인 대화상자의 이유 문구다. nil 이면 저장소의 기본 문구를 쓴다.
    func sharedSecret(keyData: Data, with peer: P256.KeyAgreement.PublicKey, reason: String?) throws -> SharedSecret
}

/// 보안 칩 키를 쓰지 못한 사유. 무효와 취소를 나눠야 지문 변경일 때만 복구 코드 화면으로 보낸다.
public enum EnclaveFailure: Error, Equatable {
    /// 지문 목록이 바뀌어(또는 다른 기기의 키라서) 키를 쓸 수 없다. 복구 코드로 다시 감싸야 한다.
    case invalidated
    /// 사람이 지문 확인을 취소했거나 시스템이 닫았다. 금고는 잠긴 채로 두고 다음 동작에서 다시 묻는다.
    case cancelled
    /// 보안 칩 · 지문을 쓸 수 없다(지문 없음 · 잠김 · 칩 없음).
    case unavailable
}
