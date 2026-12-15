import Foundation

/// 회전 보류 (#1422, #1472). 이전 버전의 팝오버 회전이 금고에 남긴 새 값이다.
/// 회전은 이제 수정 화면의 키마다 「생성」으로 하고, 저장이 확정이다. 남아 있는 보류는 잃지 않도록
/// 수정 화면이 그 칸 옆에 「보류 값 있음 — 넣기」로 보이고, 넣어 저장하면 지워진다(VaultContents.save).
/// 보류는 값 id 로 가리키고(#1485), 항목의 보류는 그 항목이 참조하는 값의 보류다.
public enum Rotation {
    public enum Failure: Error, Equatable {
        /// 보류 값이 없다.
        case noPending
    }

    /// 그 항목이 참조하는 값의 보류. 없으면 nil.
    public static func pending(_ contents: VaultContents, itemID: UUID) -> PendingSecret? {
        guard let item = contents.item(id: itemID) else { return nil }
        let valueIDs = Set(item.fields.map(\.valueID))
        return contents.pending.first { valueIDs.contains($0.valueID) }
    }

    public static func pendingValue(_ contents: VaultContents, itemID: UUID) throws -> String {
        guard let proposed = pending(contents, itemID: itemID) else { throw Failure.noPending }
        return proposed.value
    }

    /// 보류가 있는 값을 참조하는 항목들.
    public static func pendingItemIDs(_ contents: VaultContents) -> Set<UUID> {
        let valueIDs = Set(contents.pending.map(\.valueID))
        return Set(contents.items.filter { item in item.fields.contains { valueIDs.contains($0.valueID) } }.map(\.id))
    }
}
