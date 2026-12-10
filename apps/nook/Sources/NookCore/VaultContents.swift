import Foundation

/// 금고 파일의 본문 (ADR-0053 「도메인」 금고 파일). 항목과 회전 보류를 함께 담아 한 번에 암호화한다.
public struct VaultContents: Equatable, Codable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public private(set) var items: [VaultItem]
    public internal(set) var pending: [PendingSecret]

    public init(items: [VaultItem] = [], pending: [PendingSecret] = []) {
        formatVersion = Self.currentFormatVersion
        self.items = items
        self.pending = pending
    }

    public static let empty = VaultContents()

    /// 목록 순서: 환경 → 이름. 같으면 등록 순서다.
    public var sortedItems: [VaultItem] {
        items.enumerated().sorted { lhs, rhs in
            (lhs.element.environment, lhs.element.name, lhs.offset) < (rhs.element.environment, rhs.element.name, rhs.offset)
        }.map(\.element)
    }

    public func item(id: UUID) -> VaultItem? {
        items.first { $0.id == id }
    }

    /// 같은 id 면 바꾸고 아니면 더한다.
    /// 그 항목의 보류는 저장한 칸 값이 보류 값과 같거나(수정 화면에서 넣어 저장함) 그 칸이 없어졌을 때만 지운다.
    /// 보류를 넣지 않고 다른 칸만 고쳐 저장해도 보류는 남는다. 목적지에서 이미 바꾼 새 값일 수 있어 지우면 잃는다 (#1472).
    public mutating func save(_ item: VaultItem) throws {
        try item.validate()
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
        pending.removeAll { proposed in
            guard proposed.itemID == item.id else { return false }
            guard let field = item.field(named: proposed.fieldName) else { return true }
            return field.value == proposed.value
        }
    }

    public mutating func delete(id: UUID) {
        items.removeAll { $0.id == id }
        pending.removeAll { $0.itemID == id }
    }
}

/// 회전 중인 새 값. 항목 하나에 하나만 둔다. 금고 파일 안에 항목과 함께 암호화된다.
public struct PendingSecret: Equatable, Codable {
    public let itemID: UUID
    public let fieldName: String
    public let value: String

    public init(itemID: UUID, fieldName: String, value: String) {
        self.itemID = itemID
        self.fieldName = fieldName
        self.value = value
    }
}

extension PendingSecret: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PendingSecret(itemID: \(itemID), fieldName: \(fieldName), value: <masked>)" }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["itemID": itemID, "fieldName": fieldName, "value": "<masked>"])
    }
}
