import Foundation

/// 참조 추가 (docs/design/secrets.md 「흐름」 값 참조, #1507). 진입은 항상 항목이다. 이 항목에 다른 항목 필드의 값을 가리키는 필드를 하나 더한다.
/// 값은 항목의 「필드 추가」로만 생기고, 참조 추가는 이미 있는 값을 복사하지 않고 가리킨다. 값만 따로 만드는 길은 없다.
public struct ReferenceAddition: Equatable {
    /// 필드가 생길 항목.
    public var itemID: UUID
    /// 값을 가져올 항목과 그 필드.
    public var sourceItemID: UUID
    public var sourceFieldName: String
    /// 이 항목에 생길 필드의 이름 · 용도.
    public var fieldName: String
    public var purpose: Purpose

    public init(itemID: UUID, sourceItemID: UUID, sourceFieldName: String, fieldName: String, purpose: Purpose) {
        self.itemID = itemID
        self.sourceItemID = sourceItemID
        self.sourceFieldName = sourceFieldName
        self.fieldName = fieldName
        self.purpose = purpose
    }
}

/// 참조 추가 필드 열의 한 줄: 필드 이름 · 용도. 값 내용은 없다.
public struct ReferenceFieldChoice: Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let purpose: Purpose
    public let isFile: Bool
    public let valueID: UUID
    /// 이 항목에서 이미 그 값을 가리키는 필드의 이름. 없으면 nil 이다. 체크하면 토스트로 알리고 담지 않는다.
    public let existingFieldName: String?
}

extension VaultContents {
    public enum ReferenceRejection: Error, Equatable {
        /// 필드를 더할 항목이 없거나 삭제 예정이다.
        case unknownItem
        /// 값을 가져올 항목이 없거나 삭제 예정이거나 이 항목 자신이다.
        case unknownSource
        /// 값을 가져올 항목에 그 필드가 없다.
        case unknownField
        /// 이 항목에 그 값을 가리키는 필드가 이미 있다. 같은 값을 두 번 가리키면 한쪽만 고쳐도 둘 다 바뀌어 헷갈린다.
        case alreadyReferenced
    }

    /// 참조 추가의 항목 목록 열: 보이는 항목(삭제 예정 제외)에서 이 항목을 뺀 것.
    public func referenceSources(for itemID: UUID) -> [VaultItem] {
        visibleItems.filter { $0.id != itemID }
    }

    /// 참조 추가의 필드 열: 그 항목의 필드 이름 · 용도. 이 항목이 이미 가리키는 값이면 그 필드 이름을 함께 준다.
    public func referenceFields(of sourceItemID: UUID, for itemID: UUID) -> [ReferenceFieldChoice] {
        guard let source = item(id: sourceItemID) else { return [] }
        let own = item(id: itemID)?.fields ?? []
        return source.fields.map { field in
            ReferenceFieldChoice(name: field.name, purpose: field.purpose, isFile: value(id: field.valueID)?.isFile ?? field.isFile,
                                 valueID: field.valueID, existingFieldName: own.first { $0.valueID == field.valueID }?.name)
        }
    }

    /// 참조를 더한 뒤의 금고 본문. 이 본문은 그대로다. 필드를 더할 뿐이라 지워지는 값은 없다. 저장 검사(save)를 모두 거친다.
    public func addingReference(_ addition: ReferenceAddition) throws -> VaultContents {
        guard var target = item(id: addition.itemID), target.deletionRequestedAt == nil else { throw ReferenceRejection.unknownItem }
        guard addition.sourceItemID != addition.itemID, let source = item(id: addition.sourceItemID), source.deletionRequestedAt == nil else {
            throw ReferenceRejection.unknownSource
        }
        guard let sourceField = source.field(named: addition.sourceFieldName), let stored = value(id: sourceField.valueID) else {
            throw ReferenceRejection.unknownField
        }
        guard !target.fields.contains(where: { $0.valueID == stored.id }) else { throw ReferenceRejection.alreadyReferenced }
        let name = addition.fieldName.trimmingCharacters(in: .whitespaces)
        target.fields.append(VaultItem.Field(name: name, purpose: addition.purpose, valueID: stored.id))
        // 새 텍스트 필드는 편집 화면의 「필드 추가」처럼 입력 순서 끝에 Tab · 필드로 붙는다. 파일 키는 타이핑하지 않는다.
        if !stored.isFile {
            if !target.inputOrder.isEmpty { target.inputOrder.append(.tab) }
            target.inputOrder.append(.field(name: name))
        }
        var next = self
        try next.save(target)
        return next
    }

    /// 담은 참조를 모두 더해 저장한다. 하나라도 실패하면 이 본문은 그대로다 (#1512).
    public mutating func addReferences(_ additions: [ReferenceAddition]) throws {
        self = try additions.reduce(self) { try $0.addingReference($1) }
    }

    /// 그 항목만 쓰는 값. 항목이 삭제 확정되면 함께 지워진다(purge). 다른 항목도 쓰는 값은 남는다.
    /// 삭제 예정 항목과만 함께 쓰는 값도 그 항목만 쓰는 값이다. 그 항목이 곧 사라져 값도 사라진다 (#1514).
    public func valuesOnlyUsed(byItem itemID: UUID) -> [VaultValue] {
        guard let item = item(id: itemID) else { return [] }
        var seen: Set<UUID> = []
        return item.fields.map(\.valueID).filter { seen.insert($0).inserted }.compactMap { valueID in
            lastingUsages(ofValue: valueID).allSatisfy { $0.id == itemID } ? value(id: valueID) : nil
        }
    }

    /// 항목을 지운다(삭제 예정). 그 항목만 쓰는 값이 있으면 confirm(그 값을 가리키는 「항목 › 필드」, 값마다 하나)으로 먼저 묻고,
    /// 거절이면 지우지 않고 false 다. 값은 삭제 예정 동안 남아 복구하면 그대로 쓰이고, 10분 뒤 삭제 확정(purge) 때 함께 지워진다.
    @discardableResult
    public mutating func delete(id: UUID, at now: Date, confirmValueRemoval: ([String]) -> Bool) -> Bool {
        let paths = item(id: id).map { item in
            valuesOnlyUsed(byItem: id).compactMap { ValuePath.first(ofValue: $0.id, in: item) }
        } ?? []
        guard paths.isEmpty || confirmValueRemoval(paths) else { return false }
        delete(id: id, at: now)
        return true
    }
}

extension VaultItem {
    /// 이 항목에서 겹치지 않는 필드 이름: 그 이름이 비어 있으면 그대로, 있으면 「 2」 · 「 3」을 붙인다.
    /// 입력 순서가 필드를 이름으로 가리켜 한 항목 안의 필드 이름은 겹칠 수 없다.
    /// reserved 는 아직 저장하지 않은, 참조 추가에 담은 줄의 이름이다.
    public func availableFieldName(_ name: String, reserved: [String] = []) -> String {
        let taken = Set(fields.map(\.name) + reserved)
        var candidate = name
        var suffix = 2
        while taken.contains(candidate) {
            candidate = "\(name) \(suffix)"
            suffix += 1
        }
        return candidate
    }
}

/// 참조 추가에 담은 한 줄 (#1512). 저장하면 이 항목에 필드 하나가 생긴다. 값 내용은 없다.
public struct ReferenceRow: Identifiable, Equatable {
    /// 같은 값은 한 번만 담으므로 값 id 로 줄을 가른다.
    public var id: UUID { source.valueID }
    public let sourceItemID: UUID
    public let source: ReferenceFieldChoice
    /// 이 항목에 생길 필드의 이름 · 용도.
    public internal(set) var fieldName: String
    public internal(set) var purpose: Purpose
}

/// 참조 추가 열 보기의 상태 (docs/design/secrets.md 「흐름」 값 참조, #1507, #1512). 항목 목록 열 → 필드 열이 사람이 고를 때마다 오른쪽에 펼쳐진다
/// (Miller columns). 필드를 체크할 때마다 줄이 쌓이고, 다른 항목으로 옮겨도 쌓인 줄은 남는다.
/// 이 상태는 금고를 바꾸지 않는다. 「저장」이 additions() 를 VaultContents.addReferences 로 한 번에 저장한다.
public struct ReferenceBoard: Equatable {
    public enum Column: Equatable {
        case items
        case fields
    }

    /// 필드가 생길 항목.
    public let itemID: UUID
    public private(set) var sourceItemID: UUID?
    /// 담은 줄(체크한 순서).
    public private(set) var rows: [ReferenceRow] = []

    public init(itemID: UUID) {
        self.itemID = itemID
    }

    /// 보이는 열. 항목 목록 열은 늘 있고, 항목을 골라야 필드 열이 오른쪽에 붙는다.
    public var columns: [Column] {
        sourceItemID == nil ? [.items] : [.items, .fields]
    }

    /// 항목 목록 열에서 항목을 고른다. 이 항목 자신은 고르지 않는다. 담은 줄은 그대로다.
    public mutating func selectItem(_ id: UUID) {
        guard id != itemID else { return }
        sourceItemID = id
    }

    /// 지금 고른 항목의 그 필드를 담았는가.
    public func isChecked(_ choice: ReferenceFieldChoice) -> Bool {
        rows.contains { $0.sourceItemID == sourceItemID && $0.source.name == choice.name }
    }

    /// 필드 열의 체크를 바꾼다. 담은 필드면 빼고, 아니면 줄 끝에 담는다. 필드 이름 · 용도는 원 필드를 따르고 사람이 바꿀 수 있다.
    /// 이 항목이 이미 가리키거나 다른 줄로 이미 담은 값이면 담지 않고, 그 값을 가리키는 이 항목의 필드 이름을 돌려준다(화면이 토스트로 알린다).
    public mutating func toggleField(_ choice: ReferenceFieldChoice, in target: VaultItem?) -> String? {
        guard let sourceItemID else { return nil }
        if isChecked(choice) {
            removeRow(choice.valueID)
            return nil
        }
        if let existing = choice.existingFieldName { return existing }
        if let row = rows.first(where: { $0.id == choice.valueID }) {
            return row.fieldName.trimmingCharacters(in: .whitespaces).isEmpty ? row.source.name : row.fieldName
        }
        let name = target?.availableFieldName(choice.name, reserved: rows.map(\.fieldName)) ?? choice.name
        rows.append(ReferenceRow(sourceItemID: sourceItemID, source: choice, fieldName: name,
                                 purpose: choice.isFile ? .fileKey : choice.purpose))
        return nil
    }

    /// 담은 줄을 뺀다.
    public mutating func removeRow(_ id: UUID) {
        rows.removeAll { $0.id == id }
    }

    public mutating func setFieldName(_ name: String, of id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].fieldName = name
    }

    /// 용도를 바꾼다. 파일 키 값은 파일 키 용도로만 두고, 텍스트 값은 파일 키 용도가 될 수 없다.
    public mutating func setPurpose(_ purpose: Purpose, of id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }), !rows[index].source.isFile, purpose != .fileKey else { return }
        rows[index].purpose = purpose
    }

    /// 저장할 참조 추가. 담은 줄이 없거나 필드 이름이 빈 줄이 있으면 비어 있다.
    public func additions() -> [ReferenceAddition] {
        guard rows.allSatisfy({ !$0.fieldName.trimmingCharacters(in: .whitespaces).isEmpty }) else { return [] }
        return rows.map {
            ReferenceAddition(itemID: itemID, sourceItemID: $0.sourceItemID, sourceFieldName: $0.source.name,
                              fieldName: $0.fieldName, purpose: $0.purpose)
        }
    }
}
