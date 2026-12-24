import CryptoKit
import Foundation

/// 스키마 버전 4 의 금고 본문 (docs/design/migrations/vault-v5.md, #1576). 읽을 때 지금 스키마로 변환한다.
/// 이전에 저장된 금고 · 백업을 읽는 모양이라 고치지 않는다.
///
/// 앱은 금고를 연 직후 옮겨 저장하지만(VaultFile.persistMigration), 저장하지 못하면 이전 버전으로 남아 읽을 때마다 다시 변환한다. 새로 만드는 id 는 매번 같아야 한다(#1509).
enum VaultSchemaV4 {
    static let version = 4
    /// 버전 4 까지의 삭제 예정 시간. 지난 항목은 이전 앱이라면 이미 지웠을 항목이다.
    static let deletionGrace: TimeInterval = 10 * 60

    struct Tag: Decodable {
        let id: UUID
        let name: String
    }

    /// 버전 4 의 항목에만 있던 키. 나머지는 지금과 같다.
    struct Item: Decodable {
        let item: VaultItem
        let tagIDs: [UUID]
        let deletionRequestedAt: Date?

        enum CodingKeys: String, CodingKey { case tagIDs, deletionRequestedAt }

        init(from decoder: Decoder) throws {
            item = try VaultItem(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            tagIDs = try container.decodeIfPresent([UUID].self, forKey: .tagIDs) ?? []
            deletionRequestedAt = try container.decodeIfPresent(Date.self, forKey: .deletionRequestedAt)
        }
    }

    struct Contents: Decodable {
        let tags: [Tag]
        let items: [Item]
        let values: [VaultValue]
        let registeredPrograms: [AdapterRegistration]

        func migrated(at now: Date) -> VaultContents {
            let kept = items.filter { !isExpired($0.deletionRequestedAt, at: now) }
            let (categories, migratedItems) = VaultSchemaV4.categorized(kept, tags: tags)
            var contents = VaultContents(categories: categories, items: migratedItems, values: values, registeredPrograms: registeredPrograms)
            if kept.count < items.count { contents.removeUnreferencedValues() }
            return contents
        }
    }

    /// 삭제 예정 10분이 지났는가. 지나지 않은 항목은 일반 항목으로 남긴다.
    static func isExpired(_ requestedAt: Date?, at now: Date) -> Bool {
        requestedAt.map { now >= $0.addingTimeInterval(deletionGrace) } ?? false
    }

    /// 태그를 카테고리로: 순서가 가장 앞선 태그가 상위, 그다음이 하위다. 세 번째부터는 자리가 없어 이름을 메모에 남긴다.
    /// 어느 항목에도 붙지 않은 태그는 상위로 남긴다. 하위로만 쓰인 태그를 상위에도 남기면 빈 카테고리가 생겨 뺀다.
    private static func categorized(_ items: [Item], tags: [Tag]) -> ([VaultCategory], [VaultItem]) {
        var used: Set<UUID> = [], parents: Set<UUID> = [], children: [UUID: Set<UUID>] = [:]
        let migrated = items.map { old -> VaultItem in
            var item = old.item
            let attached = tags.filter { old.tagIDs.contains($0.id) }
            used.formUnion(attached.map(\.id))
            guard let parent = attached.first else { return item }
            parents.insert(parent.id)
            item.categoryID = parent.id
            if let child = attached.dropFirst().first {
                children[parent.id, default: []].insert(child.id)
                item.categoryID = childID(parent: parent.id, tag: child.id)
            }
            let rest = attached.dropFirst(2).map(\.name)
            if !rest.isEmpty {
                item.memo = [item.memo, "이전 태그: \(rest.joined(separator: ", "))"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            }
            return item
        }
        let categories = tags.filter { parents.contains($0.id) || !used.contains($0.id) }.flatMap { parent in
            [VaultCategory(id: parent.id, name: parent.name)] + tags.filter { children[parent.id]?.contains($0.id) == true }
                .map { VaultCategory(id: childID(parent: parent.id, tag: $0.id), name: $0.name, parentID: parent.id) }
        }
        return (categories, migrated)
    }

    /// 같은 태그가 여러 상위의 하위가 될 수 있어 상위마다 다른 id 다.
    static func childID(parent: UUID, tag: UUID) -> UUID {
        UUID(uuid: Array(SHA256.hash(data: Data("category/\(parent.uuidString)/\(tag.uuidString)".utf8))).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
    }
}
