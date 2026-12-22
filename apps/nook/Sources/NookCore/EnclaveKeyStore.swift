import CryptoKit
import Foundation

/// 보안 칩 키 (ADR-0053 「도메인」 보안 칩 키, ADR-0061). Secure Enclave 의 P-256 키 합의 키이고,
/// 접근 제어는 「기기 안에서 키 사용」+ 인증 방식(UnlockPolicy)이다. 키 자체는 칩 밖으로 나오지 않고
/// 칩이 감싼 표현(keyData)만 금고 머리에 둔다.
public struct EnclaveKey {
    public let keyData: Data
    public let publicKey: P256.KeyAgreement.PublicKey

    public init(keyData: Data, publicKey: P256.KeyAgreement.PublicKey) {
        self.keyData = keyData
        self.publicKey = publicKey
    }
}

/// 금고를 여는 인증 방식 (ADR-0061). 보안 칩 키의 접근 제어는 키를 만들 때 고정되므로,
/// 방식을 바꾸면 새 키를 만들어 마스터 키를 다시 감싼다.
public enum UnlockPolicy: Equatable, CaseIterable {
    /// 기본. Touch ID 또는 Mac 암호로 연다. 지문을 추가 · 삭제해도 키가 유지된다.
    case touchIDOrPassword
    /// 선택. 지금 등록된 지문 묶음으로만 연다. 지문이 바뀌면 키가 무효가 되고 복구 코드로 다시 감싼다.
    case touchIDOnly

    public static let `default` = UnlockPolicy.touchIDOrPassword
}

/// 보안 칩 키를 만들고 쓰는 자리. 앱은 Secure Enclave 구현을, 테스트는 메모리 안 가짜를 쓴다.
public protocol EnclaveKeyStore {
    /// 그 인증 방식의 새 키를 만든다. 감쌀 때는 공개 키만 쓰므로 사람에게 묻지 않는다.
    func makeKey(policy: UnlockPolicy) throws -> EnclaveKey
    /// 저장해 둔 키로 상대 공개 키와 공유 비밀을 만든다. 여기서 그 인증 방식으로 사람에게 묻는다.
    /// reason 은 확인 대화상자의 이유 문구다. nil 이면 저장소의 기본 문구를 쓴다.
    func sharedSecret(keyData: Data, with peer: P256.KeyAgreement.PublicKey, policy: UnlockPolicy, reason: String?) throws -> SharedSecret
}

/// 보안 칩 키를 쓰지 못한 사유. 무효와 취소를 나눠야 지문 변경일 때만 복구 코드 화면으로 보낸다.
public enum EnclaveFailure: Error, Equatable {
    /// 지문 목록이 바뀌어(Touch ID 만) 또는 다른 기기의 키라서 키를 쓸 수 없다. 복구 코드로 다시 감싸야 한다.
    case invalidated
    /// 사람이 지문 확인을 취소했거나 시스템이 닫았다. 금고는 잠긴 채로 두고 다음 동작에서 다시 묻는다.
    case cancelled
    /// 보안 칩 · 지문을 쓸 수 없다(지문 없음 · 잠김 · 칩 없음).
    case unavailable
    /// Touch ID 만으로 쓰는 키인데 지금 Touch ID 를 쓸 수 없다. 사유마다 푸는 방법이 달라 나눈다 (#1552, #1558).
    case touchIDUnavailable(TouchIDBlock)
}

/// 지금 Touch ID 를 쓸 수 없는 사유 (#1558).
public enum TouchIDBlock: Equatable, CaseIterable {
    /// 덮개를 닫았거나 센서에 닿지 않는다. 덮개를 열면 그대로 열린다.
    case notReachable
    /// 등록된 지문이 없다. 지문 목록에 묶인 키라 지문을 다시 등록해도 복구 코드가 필요하다.
    case notEnrolled
    /// 지문이 여러 번 맞지 않아 macOS 가 Touch ID 를 잠갔다. Mac 암호로 화면 잠금을 풀면 다시 쓸 수 있다.
    case lockedOut

    /// 화면에 보이는 사유와 푸는 방법.
    public var text: String {
        switch self {
        case .notReachable: return "덮개를 닫았으면 열고 다시 여세요."
        case .notEnrolled: return "등록된 지문이 없습니다. 시스템 설정에서 지문을 등록한 뒤 복구 코드로 여세요."
        case .lockedOut: return "지문이 여러 번 맞지 않아 Touch ID 가 잠겼습니다. 화면을 잠갔다가 Mac 암호로 푼 뒤 다시 여세요."
        }
    }
}
