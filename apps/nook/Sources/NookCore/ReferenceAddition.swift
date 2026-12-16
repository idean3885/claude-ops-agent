import Foundation

/// 참조 추가 (ADR-0053 「흐름」 값 참조, #1507). 진입은 항상 항목이다. 이 항목에 다른 항목 필드의 값을 가리키는 필드를 하나 더한다.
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
    /// 이 항목에 그 값을 가리키는 필드가 이미 있다. 고를 수 없다.
    public let alreadyReferenced: Bool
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

    /// 참조 추가의 필드 열: 그 항목의 필드 이름 · 용도. 이 항목이 이미 가리키는 값의 필드는 표시만 하고 고를 수 없다.
    public func referenceFields(of sourceItemID: UUID, for itemID: UUID) -> [ReferenceFieldChoice] {
        guard let source = item(id: sourceItemID) else { return [] }
        let taken = Set(item(id: itemID)?.fields.map(\.valueID) ?? [])
        return source.fields.map { field in
            ReferenceFieldChoice(name: field.name, purpose: field.purpose, isFile: value(id: field.valueID)?.isFile ?? field.isFile,
                                 alreadyReferenced: taken.contains(field.valueID))
        }
    }

    /// 참조를 더한 뒤의 금고 본문. 이 본문은 그대로다. 필드를 더할 뿐이라 지워지는 값은 없다. 저장 검사(save)를 모두 거친다.
    public func addingReference(_ addition: ReferenceAddition) throws -> VaultContents {
        guard var target = item(id: addition.itemID), target.deletedAt == nil else { throw ReferenceRejection.unknownItem }
        guard addition.sourceItemID != addition.itemID, let source = item(id: addition.sourceItemID), source.deletedAt == nil else {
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

    /// 참조를 더해 저장한다. 실패하면 이 본문은 그대로다.
    public mutating func addReference(_ addition: ReferenceAddition) throws {
        self = try addingReference(addition)
    }

    /// change 를 적용한다. 그 때문에 마지막 참조가 사라지는 값이 있으면 confirm(그 값을 가리키던 「항목 › 필드」, 값마다 하나)으로
    /// 먼저 묻고, 거절이면 이 본문을 바꾸지 않고 false 다. 확인 없이 값을 지우면 다른 항목에서 다시 쓸 값을 모르는 사이 잃는다.
    @discardableResult
    public mutating func applyConfirmingRemoval(_ change: (inout VaultContents) throws -> Void,
                                                confirm: ([String]) -> Bool) throws -> Bool {
        var next = self
        try change(&next)
        let removed = values.filter { next.value(id: $0.id) == nil }
        let paths = removed.compactMap { ValuePath.all(ofValue: $0.id, in: self).first }
        guard removed.isEmpty || confirm(paths) else { return false }
        self = next
        return true
    }

    /// 그 항목만 쓰는 값. 항목이 삭제 확정되면 함께 지워진다(purge). 다른 항목(삭제 예정 포함)도 쓰는 값은 남는다.
    public func valuesOnlyUsed(byItem itemID: UUID) -> [VaultValue] {
        guard let item = item(id: itemID) else { return [] }
        var seen: Set<UUID> = []
        return item.fields.map(\.valueID).filter { seen.insert($0).inserted }.compactMap { valueID in
            usages(ofValue: valueID).map(\.id) == [itemID] ? value(id: valueID) : nil
        }
    }

    /// 항목을 지운다(삭제 예정). 그 항목만 쓰는 값이 있으면 confirm(그 값을 가리키는 「항목 › 필드」, 값마다 하나)으로 먼저 묻고,
    /// 거절이면 지우지 않고 false 다. 값은 삭제 예정 동안 남아 복구하면 그대로 쓰이고, 10분 뒤 삭제 확정(purge) 때 함께 지워진다.
    @discardableResult
    public mutating func delete(id: UUID, at now: Date, confirmValueRemoval: ([String]) -> Bool) -> Bool {
        let paths = valuesOnlyUsed(byItem: id).compactMap { ValuePath.all(ofValue: $0.id, in: self).first }
        guard paths.isEmpty || confirmValueRemoval(paths) else { return false }
        delete(id: id, at: now)
        return true
    }

    /// 금고에서 그 값과 내용이 같은 다른 값(종류와 내용만 본다). 같은 내용을 새로 넣을 때 참조로 바꿀 후보다.
    public func valuesWithSameContent(as value: VaultValue) -> [VaultValue] {
        values.filter { $0.id != value.id && $0.hasSameValue(as: value) }
    }
}

extension VaultItem {
    /// 이 항목에서 겹치지 않는 필드 이름: 그 이름이 비어 있으면 그대로, 있으면 「 2」 · 「 3」을 붙인다.
    /// 입력 순서가 필드를 이름으로 가리켜 한 항목 안의 필드 이름은 겹칠 수 없다.
    public func availableFieldName(_ name: String) -> String {
        let taken = Set(fields.map(\.name))
        var candidate = name
        var suffix = 2
        while taken.contains(candidate) {
            candidate = "\(name) \(suffix)"
            suffix += 1
        }
        return candidate
    }
}

/// 참조 추가 열 보기의 상태 (ADR-0053 「흐름」 값 참조, #1507). 항목 목록 열 → 필드 열이 사람이 고를 때마다 오른쪽에 펼쳐진다
/// (Miller columns). 이 상태는 금고를 바꾸지 않는다. 「저장」이 addition() 을 VaultContents.addReference 로 한 번에 저장한다.
public struct ReferenceBoard: Equatable {
    public enum Column: Equatable {
        case items
        case fields
    }

    /// 필드가 생길 항목.
    public let itemID: UUID
    public private(set) var sourceItemID: UUID?
    public private(set) var sourceField: ReferenceFieldChoice?
    /// 이 항목에 생길 필드의 이름. 필드를 고르면 원 필드 이름(이 항목에서 겹치면 번호를 붙인 이름)으로 채운다.
    public var fieldName = ""
    public private(set) var purpose: Purpose = .general

    public init(itemID: UUID) {
        self.itemID = itemID
    }

    /// 보이는 열. 항목 목록 열은 늘 있고, 항목을 골라야 필드 열이 오른쪽에 붙는다.
    public var columns: [Column] {
        sourceItemID == nil ? [.items] : [.items, .fields]
    }

    /// 항목 목록 열에서 항목을 고른다. 이 항목 자신은 고르지 않는다. 고른 필드는 풀린다.
    public mutating func selectItem(_ id: UUID) {
        guard id != itemID else { return }
        sourceItemID = id
        sourceField = nil
        fieldName = ""
        purpose = .general
    }

    /// 필드 열에서 필드를 고른다. 이미 참조한 값의 필드는 고르지 않는다. 필드 이름 · 용도는 원 필드를 따르고 사람이 바꿀 수 있다.
    public mutating func selectField(_ choice: ReferenceFieldChoice, in item: VaultItem?) {
        guard sourceItemID != nil, !choice.alreadyReferenced else { return }
        sourceField = choice
        fieldName = item?.availableFieldName(choice.name) ?? choice.name
        purpose = choice.isFile ? .fileKey : choice.purpose
    }

    /// 용도를 바꾼다. 파일 키 값은 파일 키 용도로만 두고, 텍스트 값은 파일 키 용도가 될 수 없다.
    public mutating func setPurpose(_ purpose: Purpose) {
        guard let sourceField, !sourceField.isFile, purpose != .fileKey else { return }
        self.purpose = purpose
    }

    /// 저장할 참조 추가. 항목 · 필드 · 필드 이름이 모두 정해졌을 때만 있다.
    public func addition() -> ReferenceAddition? {
        guard let sourceItemID, let sourceField, !fieldName.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return ReferenceAddition(itemID: itemID, sourceItemID: sourceItemID, sourceFieldName: sourceField.name,
                                 fieldName: fieldName, purpose: purpose)
    }
}
