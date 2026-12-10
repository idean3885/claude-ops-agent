import Foundation

/// 에이전트 승인 윈도우 (ADR-0053 「도메인」 승인 윈도우, #1468). 항목마다 따로 15분이다.
/// 지문 확인으로 승인한 시각부터 재고, 쓸 때마다 늘리지 않는다. 금고를 잠그면 모두 지운다.
public final class ItemApprovals {
    private let window: TimeInterval
    private let now: () -> Date
    private var approvedUntil: [UUID: Date] = [:]

    public init(window: TimeInterval = VaultLock.approvalWindow, now: @escaping () -> Date = Date.init) {
        self.window = window
        self.now = now
    }

    public func isApproved(_ itemID: UUID) -> Bool {
        guard let until = approvedUntil[itemID] else { return false }
        if now() < until { return true }
        approvedUntil[itemID] = nil
        return false
    }

    public func approve(_ itemID: UUID) {
        approvedUntil[itemID] = now().addingTimeInterval(window)
    }

    /// 잠그기 · 화면 잠금 · 종료.
    public func revokeAll() {
        approvedUntil.removeAll()
    }
}
