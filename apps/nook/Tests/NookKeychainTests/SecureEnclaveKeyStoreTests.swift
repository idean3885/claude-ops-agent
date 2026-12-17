import LocalAuthentication
import NookCore
import XCTest
@testable import NookKeychain

/// 보안 칩 키 사용 실패의 구분 (docs/design/secrets.md 「흐름」 지문 변경). 실제 보안 칩 · 지문 대화상자는 부르지 않는다.
final class SecureEnclaveKeyStoreTests: XCTestCase {
    // 사람이 지문 확인을 닫은 것은 키 무효가 아니다. 무효로 보면 취소할 때마다 복구 코드 화면이 뜬다.
    func test_지문_확인을_취소하면_무효가_아니라_취소다() {
        for code: LAError.Code in [.userCancel, .appCancel, .systemCancel, .userFallback, .authenticationFailed] {
            XCTAssertEqual(SecureEnclaveKeyStore.classify(code), .cancelled, "\(code)")
        }
    }

    // 지문이 없거나 잠긴 상태는 복구 코드로 다시 감싸도 새 키를 쓸 수 없다. 무효와 나눠 안내한다.
    func test_지문을_쓸_수_없는_상태는_사용_불가다() {
        for code: LAError.Code? in [.biometryLockout, .biometryNotEnrolled, .biometryNotAvailable, nil] {
            XCTAssertEqual(SecureEnclaveKeyStore.classify(code), .unavailable, "\(String(describing: code))")
        }
    }
}
