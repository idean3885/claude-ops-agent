import Foundation

/// 회전 보류 (#1422, #1472). 이전 버전의 팝오버 회전이 금고에 남긴 새 값이다.
/// 회전은 이제 수정 화면의 키마다 「생성」으로 하고, 저장이 확정이다. 남아 있는 보류는 잃지 않도록
/// 수정 화면이 그 칸 옆에 「보류 값 있음 — 넣기」로 보이고, 넣어 저장하면 지워진다(VaultContents.save).
public enum Rotation {
    public enum Failure: Error, Equatable {
        /// 보류 값이 없다.
        case noPending
    }

    /// 그 항목의 보류. 없으면 nil.
    public static func pending(_ contents: VaultContents, itemID: UUID) -> PendingSecret? {
        contents.pending.first { $0.itemID == itemID }
    }

    public static func pendingValue(_ contents: VaultContents, itemID: UUID) throws -> String {
        guard let proposed = pending(contents, itemID: itemID) else { throw Failure.noPending }
        return proposed.value
    }

    public static func pendingItemIDs(_ contents: VaultContents) -> Set<UUID> {
        Set(contents.pending.map(\.itemID))
    }
}
