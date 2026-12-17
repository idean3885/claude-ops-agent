import NookModules
import XCTest
@testable import NookCore

/// 셸에 알리는 상태 한 줄 (#1488).
final class VaultStatusLineTests: XCTestCase {
    private let unlocked = VaultLock.State.unlocked(until: Date(timeIntervalSince1970: 0))

    func test_잠금과_열림을_알린다() {
        XCTAssertEqual(VaultStatusLine.of(vaultExists: true, lock: .locked, accessibilityTrusted: true).text, "금고 잠김")
        XCTAssertEqual(VaultStatusLine.of(vaultExists: true, lock: unlocked, accessibilityTrusted: true).text, "금고 열림")
    }

    // 권한이 꺼져 있으면 금고가 열려 있어도 입력되지 않는다. 잠김 · 열림만 보이면 사람이 이유를 찾지 못한다.
    func test_손쉬운_사용이_꺼져_있으면_잠김_열림보다_먼저_알린다() {
        for lock in [VaultLock.State.locked, unlocked] {
            XCTAssertEqual(VaultStatusLine.of(vaultExists: true, lock: lock, accessibilityTrusted: false).text, "손쉬운 사용이 꺼져 있습니다")
        }
    }

    func test_금고를_쓸_수_없으면_그것부터_알린다() {
        XCTAssertEqual(VaultStatusLine.of(vaultExists: false, lock: .locked, accessibilityTrusted: false), .missing)
        XCTAssertEqual(VaultStatusLine.of(vaultExists: true, lock: .needsRecovery, accessibilityTrusted: false), .needsRecovery)
    }

    // 셸은 모양이 다른 상태를 버린다. 문구가 길면 상태가 보이지 않는다.
    func test_모든_문구가_셸이_읽는_모양이다() {
        for line in VaultStatusLine.allCases {
            XCTAssertNotNil(ModuleStatus(ModuleStatus(level: .ok, text: line.text).info))
        }
    }
}
