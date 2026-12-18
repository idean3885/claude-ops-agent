import Foundation

/// 금고 파일의 본문 (ADR-0053 「도메인」 금고 파일). 항목 · 값 · 회전 보류를 함께 담아 한 번에 암호화한다.
/// 형식 2(#1485)부터 필드는 값을 담지 않고 values 의 값을 id 로 참조한다. 형식 1(필드가 값을 직접 가진 본문)은 읽을 때 옮긴다(LegacyVault).
/// 형식 3(#1507)부터 값은 이름을 가진다. 형식 2 는 읽을 때 값 이름을 필드 이름으로 채운다(fillMissingValueNames).
public struct VaultContents: Equatable, Codable {
    public static let currentFormatVersion = 3
    static let unnamedValuesFormatVersion = 2

    public var formatVersion: Int
    public private(set) var items: [VaultItem]
    /// 단독 값 (ADR-0053 「도메인」 값). 참조가 없어진 값은 남기지 않는다.
    public private(set) var values: [VaultValue]
    public internal(set) var pending: [PendingSecret]
    /// 사람이 등록한 프로그램 어댑터 (ADR-0053 「도메인」 어댑터 등록표, #1485). 앱에 든 어댑터는 adapterRegistry 가 더한다.
    /// 이 키가 없는 이전 금고는 등록한 프로그램이 없는 것으로 읽는다.
    public internal(set) var registeredPrograms: [AdapterRegistration]

    public init() {
        formatVersion = Self.currentFormatVersion
        items = []
        values = []
        pending = []
        registeredPrograms = []
    }

    init(items: [VaultItem], values: [VaultValue], pending: [PendingSecret], registeredPrograms: [AdapterRegistration] = []) {
        formatVersion = Self.currentFormatVersion
        self.items = items
        self.values = values
        self.pending = pending
        self.registeredPrograms = registeredPrograms
    }

    public static let empty = VaultContents()

    enum CodingKeys: String, CodingKey {
        case formatVersion, items, values, pending, registeredPrograms
    }

    /// 형식 1 · 2 는 새 형식으로 옮겨 읽고, 모르는 형식은 읽지 않는다.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .formatVersion)
        switch version {
        case LegacyVault.formatVersion:
            self = try LegacyVault.Contents(from: decoder).migrated()
        case Self.unnamedValuesFormatVersion, Self.currentFormatVersion:
            formatVersion = Self.currentFormatVersion
            items = try container.decode([VaultItem].self, forKey: .items)
            values = try container.decode([VaultValue].self, forKey: .values)
            pending = try container.decode([PendingSecret].self, forKey: .pending)
            registeredPrograms = try container.decodeIfPresent([AdapterRegistration].self, forKey: .registeredPrograms) ?? []
            fillMissingValueNames()
        default:
            throw VaultFile.Failure.unsupportedVersion
        }
    }

    /// 이름이 없는 값(형식 2 까지)에 이름을 채운다: 그 값을 처음 참조하는 필드의 이름이다(항목 저장 순서 → 필드 순서).
    /// 같은 항목이 쓰는 값끼리 이름이 겹치면 뒤에 채우는 값에 「 2」 · 「 3」을 붙여 가른다. 같은 항목의 두 값이 같은 이름이면
    /// 이름으로 두 값을 가를 수 없다. 서로 다른 항목에서만 쓰는 값은 이름이 같아도 둔다. 화면은 값 이름이 아니라 「항목 › 필드」로 값을 가리킨다.
    private mutating func fillMissingValueNames() {
        var named: Set<UUID> = Set(values.filter(\.hasName).map(\.id))
        for item in items {
            for field in item.fields {
                guard let index = values.firstIndex(where: { $0.id == field.valueID }), !named.contains(field.valueID) else { continue }
                let neighbours = Set(items.filter { $0.fields.contains { $0.valueID == field.valueID } }
                    .flatMap { $0.fields.map(\.valueID) })
                let taken = Set(values.filter { neighbours.contains($0.id) && named.contains($0.id) }.map(\.name))
                var candidate = field.name
                var suffix = 2
                while taken.contains(candidate) {
                    candidate = "\(field.name) \(suffix)"
                    suffix += 1
                }
                values[index].name = candidate
                named.insert(field.valueID)
            }
        }
    }

    /// 목록 순서: 환경 → 이름. 같으면 등록 순서다. 삭제 예정 항목도 들어 있다.
    public var sortedItems: [VaultItem] {
        items.enumerated().sorted { lhs, rhs in
            (lhs.element.environment, lhs.element.name, lhs.offset) < (rhs.element.environment, rhs.element.name, rhs.offset)
        }.map(\.element)
    }

    /// 보이는 항목: 삭제 예정을 뺀 목록이다. 단축키 목록 · 에이전트 요청은 이 목록만 본다(ADR-0053 「도메인」 삭제 예정).
    public var visibleItems: [VaultItem] {
        sortedItems.filter { $0.deletedAt == nil }
    }

    public func item(id: UUID) -> VaultItem? {
        items.first { $0.id == id }
    }

    public func value(id: UUID) -> VaultValue? {
        values.first { $0.id == id }
    }

    // MARK: 값 참조

    /// 항목의 필드와 그 값. 가리키는 값이 없으면 아무것도 돌려주지 않고 실패한다.
    public func resolvedFields(of item: VaultItem) throws -> [ResolvedField] {
        try item.fields.map(resolved)
    }

    public func resolved(_ field: VaultItem.Field) throws -> ResolvedField {
        guard let stored = value(id: field.valueID) else { throw VaultItem.Rejection.missingValue }
        return ResolvedField(field: field, stored: stored)
    }

    /// 입력 순서를 타이핑 단계로 바꾼다. 순서가 가리키는 필드나 값이 없으면 아무것도 타이핑하지 않도록 실패한다.
    public func typingSteps(for item: VaultItem) throws -> [TypingStep] {
        try item.deliveryOrder.map { step in
            switch step {
            case .field(let fieldName):
                guard let field = item.field(named: fieldName) else { throw VaultItem.Rejection.unknownFieldInOrder }
                let resolved = try resolved(field)
                // 파일 키는 한 글자씩 치지 않고 붙여 넣는다 (#1544). 수 KiB 를 치면 느리고 받는 앱이 글자를 놓친다.
                guard field.isFile == resolved.isFile else { throw VaultItem.Rejection.purposeKindMismatch }
                guard resolved.isFile else { return .text(resolved.value) }
                guard let text = FileKeyPaste.pasteText(base64: resolved.value) else { throw VaultItem.Rejection.fileKeyNotText }
                return .paste(text)
            case .tab: return .tab
            case .enter: return .enter
            }
        }
    }

    /// 그 값을 쓰는 곳(참조하는 항목). 삭제 예정 항목도 쓰는 곳이다. 복구하면 그 값을 다시 쓴다.
    public func usages(ofValue valueID: UUID) -> [VaultItem] {
        sortedItems.filter { item in item.fields.contains { $0.valueID == valueID } }
    }

    /// 그 값을 앞으로도 쓸 곳: 삭제 예정이 아닌 항목만이다. 값이 사라지기 전에 확인받을지는 이것으로 정한다.
    /// 삭제 예정 항목을 쓰는 곳으로 치면, 같은 값을 쓰는 항목을 차례로 지울 때 확인 없이 값을 잃는다 (#1514).
    public func lastingUsages(ofValue valueID: UUID) -> [VaultItem] {
        usages(ofValue: valueID).filter { $0.deletedAt == nil }
    }

    public enum ValueRejection: Error, Equatable {
        /// 쓰는 곳이 남아 있어 지우지 않는다. 그 항목들의 id 다.
        case inUse([UUID])
        /// 그 id 의 값이 없다.
        case unknownValue
        /// 그 id 의 항목이 없다.
        case unknownItem
        /// 항목에 그 이름의 칸이 없다.
        case unknownField
        /// 값 이름이 비었다 (#1507). 새 값의 이름은 그 값을 만든 필드의 이름이라 비지 않는다.
        case emptyName
    }

    /// 값을 지운다. 쓰는 곳이 하나라도 남아 있으면 지우지 않는다(docs/design/secrets.md 「흐름」 값 참조).
    public mutating func deleteValue(id valueID: UUID) throws {
        guard values.contains(where: { $0.id == valueID }) else { throw ValueRejection.unknownValue }
        let users = usages(ofValue: valueID)
        guard users.isEmpty else { throw ValueRejection.inUse(users.map(\.id)) }
        values.removeAll { $0.id == valueID }
        pending.removeAll { $0.valueID == valueID }
    }

    /// 편집 저장 (docs/design/secrets.md 「흐름」 값 참조, #1512). 이번에 넣은 값과 내용이 같은 값을 다른 항목이 쓰고 있으면 새 값을 두지 않고 그 값을
    /// 가리킨다. 넣은 값을 여러 항목이 함께 쓰고 있었으면 가리키던 필드를 모두 옮긴다. 그 항목만 옮기면 같은 내용의 값이 둘로 남아 회전이 어긋난다.
    /// 가리키게 된 기존 값의 「항목 › 필드」(값마다 하나)를 돌려준다. 화면은 이것을 토스트로 알린다.
    /// 그 밖에 마지막 참조가 사라지는 값(삭제 예정 항목만 남는 값 포함)이 있으면 confirm(그 값을 가리키던 「항목 › 필드」, 값마다 하나)으로 먼저 묻고,
    /// 거절이면 이 본문을 바꾸지 않고 nil 이다. 확인 없이 값을 지우면 다른 항목에서 다시 쓸 값을 모르는 사이 잃는다.
    @discardableResult
    public mutating func saveReferencingExisting(_ draft: ItemDraft, confirm: ([String]) -> Bool) throws -> [String]? {
        var next = self
        try next.save(draft)
        var replaced: Set<UUID> = []
        var paths: [String] = []
        for field in draft.item.fields {
            guard !replaced.contains(field.valueID), let written = draft.values.last(where: { $0.id == field.valueID }),
                  let existing = next.existingValue(for: written) else { continue }
            paths.append(existing.path)
            next.redirect(from: written.id, to: existing.valueID)
            replaced.insert(written.id)
        }
        // 기존 값으로 옮긴 값은 내용이 그대로 남아 있어 묻지 않는다.
        let removedPaths = values.filter { !replaced.contains($0.id) && next.lastingUsages(ofValue: $0.id).isEmpty }
            .compactMap { value in lastingUsages(ofValue: value.id).first.flatMap { ValuePath.first(ofValue: value.id, in: $0) } }
        guard removedPaths.isEmpty || confirm(removedPaths) else { return nil }
        self = next
        return paths
    }

    /// 저장한 값 대신 가리킬 기존 값과 그 「항목 › 필드」. 아래는 가리키지 않고 따로 둔다.
    /// - 빈 값: 아직 채우지 않은 필드끼리 묶인다.
    /// - 옮길 항목 가운데 하나라도 이미 가리키는 값: 한 항목의 두 필드(계정 · 암호 등)가 묶여 한쪽을 바꾸면 둘 다 바뀐다.
    /// - 비밀 값에 대한 비밀이 아닌 값: 비밀이 화면에 보이는 값이 된다.
    /// - 삭제 예정 항목만 쓰는 값: 보이지 않는 항목을 가리키는 안내가 된다.
    /// - 회전 보류가 남은 값: 옮기면 보류도 지워져 대상에서 이미 바꾼 새 값을 잃는다.
    private func existingValue(for written: VaultValue) -> (valueID: UUID, path: String)? {
        guard !written.value.isEmpty, !pending.contains(where: { $0.valueID == written.id }) else { return nil }
        let moving = usages(ofValue: written.id)
        for candidate in values where candidate.id != written.id && candidate.hasSameValue(as: written) {
            guard candidate.isSecret || !written.isSecret,
                  !moving.contains(where: { $0.fields.contains { $0.valueID == candidate.id } }),
                  let user = visibleItems.first(where: { $0.fields.contains { $0.valueID == candidate.id } }),
                  let field = user.fields.first(where: { $0.valueID == candidate.id }) else { continue }
            return (candidate.id, ValuePath.of(user, field: field.name))
        }
        return nil
    }

    /// 한 값을 가리키던 모든 필드가 다른 값을 가리키게 하고, 참조가 없어진 값을 지운다.
    private mutating func redirect(from oldID: UUID, to newID: UUID) {
        for itemIndex in items.indices {
            for fieldIndex in items[itemIndex].fields.indices where items[itemIndex].fields[fieldIndex].valueID == oldID {
                items[itemIndex].fields[fieldIndex].valueID = newID
            }
        }
        removeUnreferencedValues()
    }

    // MARK: 저장

    /// 항목을 저장한다. 같은 id 면 바꾸고 아니면 더한다. 실패하면 금고 본문은 그대로다. values 는 이번에 새로 넣거나 바꾸는 값이다.
    /// 기존 값과 같은 id 의 값을 넣으면 그 값을 참조하는 모든 필드가 새 값을 쓰고 이전 값은 남지 않는다.
    /// 칸이 가리키는 값이 모두 있어야 하고, 파일 키 용도의 칸만 파일 값을 가리킨다. 참조가 없어진 값은 지운다.
    /// 회전 보류는 그 값이 보류 값과 같아졌거나(수정 화면에서 넣어 저장함) 값이 없어졌을 때만 지운다.
    /// 보류를 넣지 않고 다른 칸만 고쳐 저장해도 보류는 남는다. 목적지에서 이미 바꾼 새 값일 수 있어 지우면 잃는다 (#1472).
    public mutating func save(_ item: VaultItem, values changed: [VaultValue] = []) throws {
        try item.validate()
        guard changed.allSatisfy(\.hasName) else { throw ValueRejection.emptyName }
        var next = self
        for value in changed {
            if let index = next.values.firstIndex(where: { $0.id == value.id }) {
                next.values[index] = value
            } else {
                next.values.append(value)
            }
        }
        if let index = next.items.firstIndex(where: { $0.id == item.id }) {
            // 삭제 예정은 delete · restore 로만 바뀐다. 수정 저장이 삭제 예정을 풀지 않는다.
            var item = item
            item.deletedAt = next.items[index].deletedAt
            next.items[index] = item
        } else {
            next.items.append(item)
        }
        let changedIDs = Set(changed.map(\.id)).union(item.fields.map(\.valueID))
        for checked in next.items where checked.fields.contains(where: { changedIDs.contains($0.valueID) }) {
            for field in checked.fields {
                guard let stored = next.value(id: field.valueID) else { throw VaultItem.Rejection.missingValue }
                guard field.isFile == stored.isFile else { throw VaultItem.Rejection.purposeKindMismatch }
            }
        }
        next.removeUnreferencedValues()
        self = next
    }

    public mutating func save(_ draft: ItemDraft) throws {
        try save(draft.item, values: draft.values)
    }

    /// 참조가 없어진 값과, 값이 없어졌거나 보류 값과 같아진 회전 보류를 지운다.
    private mutating func removeUnreferencedValues() {
        let referenced = Set(items.flatMap { $0.fields.map(\.valueID) })
        values.removeAll { !referenced.contains($0.id) }
        let remaining = values
        pending.removeAll { proposed in
            guard let stored = remaining.first(where: { $0.id == proposed.valueID }) else { return true }
            return stored.value == proposed.value
        }
    }

    // MARK: 삭제 예정 · 복구

    /// 삭제 예정으로 머무는 시간 (ADR-0053 「도메인」 삭제 예정).
    public static let deletionGrace: TimeInterval = 10 * 60

    public enum DeletionRejection: Error, Equatable {
        /// 그 id 의 항목이 없다.
        case unknownItem
        /// 삭제 예정이 아니다.
        case notPending
        /// 삭제 예정 10분이 지났다.
        case expired
    }

    /// 항목을 지운다: 삭제 예정으로 두고 그 시각을 남긴다. 10분 뒤 purge 가 금고에서 지운다.
    /// 이미 삭제 예정이면 처음 시각을 그대로 둔다.
    public mutating func delete(id: UUID, at now: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].deletedAt == nil else { return }
        items[index].deletedAt = now
    }

    /// 삭제 예정 항목을 되살린다. 10분이 지났으면 되살리지 않는다.
    public mutating func restore(id: UUID, at now: Date) throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw DeletionRejection.unknownItem }
        guard let deletedAt = items[index].deletedAt else { throw DeletionRejection.notPending }
        guard now < deletedAt.addingTimeInterval(Self.deletionGrace) else { throw DeletionRejection.expired }
        items[index].deletedAt = nil
    }

    /// ⌘Z: among(포커스된 목록의 항목) 가운데 삭제 예정이고 10분이 지나지 않은 항목을 가장 최근에 지운 것부터 하나 되살린다.
    /// 되살린 항목을 돌려주고, 없으면 nil 이다.
    @discardableResult
    public mutating func restoreMostRecent(among ids: Set<UUID>, at now: Date) -> VaultItem? {
        let candidate = items
            .filter { ids.contains($0.id) }
            .compactMap { item in item.deletedAt.map { (item, $0) } }
            .filter { now < $0.1.addingTimeInterval(Self.deletionGrace) }
            .max { $0.1 < $1.1 }?.0
        guard let candidate, (try? restore(id: candidate.id, at: now)) != nil else { return nil }
        return item(id: candidate.id)
    }

    /// 삭제 예정 10분이 지난 항목을 금고에서 지우고, 지운 항목의 id 를 돌려준다. 참조가 없어진 값도 함께 지운다.
    /// 잠긴 동안에는 지울 수 없으므로 금고를 열 때마다 이 함수로 지난 것을 바로 지운다(docs/design/secrets.md 「흐름」 삭제 · 복구).
    @discardableResult
    public mutating func purge(at now: Date) -> [UUID] {
        let expired = items.filter { item in
            guard let deletedAt = item.deletedAt else { return false }
            return now >= deletedAt.addingTimeInterval(Self.deletionGrace)
        }.map(\.id)
        guard !expired.isEmpty else { return [] }
        items.removeAll { expired.contains($0.id) }
        removeUnreferencedValues()
        return expired
    }
}

/// 회전 중인 새 값 (#1422, #1472). 금고의 값 하나에 대한 보류이고, 금고 파일 안에 항목과 함께 암호화된다.
/// 형식 2(#1485)부터 항목 · 칸 이름이 아니라 값 id 로 가리킨다. 값을 바꾸면 그 값을 참조하는 모든 칸에 반영되기 때문이다.
public struct PendingSecret: Equatable, Codable {
    public let valueID: UUID
    public let value: String

    public init(valueID: UUID, value: String) {
        self.valueID = valueID
        self.value = value
    }
}

extension PendingSecret: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PendingSecret(valueID: \(valueID), value: <masked>)" }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["valueID": valueID, "value": "<masked>"])
    }
}
