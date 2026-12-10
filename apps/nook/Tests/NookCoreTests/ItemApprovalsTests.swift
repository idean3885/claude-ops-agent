import XCTest
@testable import NookCore

/// 에이전트 승인 윈도우 (ADR-0053 「도메인」 승인 윈도우: 에이전트 승인은 항목마다 따로 15분, #1468).
final class ItemApprovalsTests: XCTestCase {
    private let clock = TestClock()

    // 승인한 항목은 15분 동안 지문 없이 다시 쓰고, 15분이 지나면 다시 묻는다. 쓸 때마다 늘리지 않는다.
    func test_항목_승인은_승인한_시각부터_15분_유지된다() {
        let approvals = ItemApprovals(now: { [clock] in clock.now })
        let item = UUID()
        XCTAssertFalse(approvals.isApproved(item))
        approvals.approve(item)
        clock.advance(14 * 60)
        XCTAssertTrue(approvals.isApproved(item))
        clock.advance(59)
        XCTAssertTrue(approvals.isApproved(item))
        clock.advance(1)
        XCTAssertFalse(approvals.isApproved(item))
    }

    // 한 항목의 승인으로 다른 항목을 쓰면 사람이 보지 않은 자격이 쓰인다.
    func test_한_항목의_승인은_다른_항목에_쓰이지_않는다() {
        let approvals = ItemApprovals(now: { [clock] in clock.now })
        let approved = UUID()
        approvals.approve(approved)
        XCTAssertTrue(approvals.isApproved(approved))
        XCTAssertFalse(approvals.isApproved(UUID()))
    }

    // 잠그기 · 화면 잠금 뒤에는 금고와 함께 에이전트 승인도 지운다.
    func test_잠그면_모든_항목_승인을_지운다() {
        let approvals = ItemApprovals(now: { [clock] in clock.now })
        let item = UUID()
        approvals.approve(item)
        approvals.revokeAll()
        XCTAssertFalse(approvals.isApproved(item))
    }
}
