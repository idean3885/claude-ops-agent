import Foundation

/// 태그 (ADR-0062, #1571): 항목에 여러 개 붙이는 이름표. 순서는 금고의 태그 목록(VaultContents.tags)에서의 위치이고 번호를 저장하지 않는다.
/// 항목은 태그의 id 만 가져, 이름을 바꾸거나 순서를 옮겨도 항목은 그대로다.
public struct VaultTag: Equatable, Codable, Identifiable {
    public let id: UUID
    public internal(set) var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }

    /// 금고 목록의 속도를 지키는 제한 (ADR-0062 「측정」). 넘는 것을 새로 만들거나 붙이지 못할 뿐, 이미 저장된 것은 지우지 않는다.
    public static let perItemLimit = 10
    public static let totalLimit = 50
    public static let nameLimit = 30

    public enum Rejection: Error, Equatable {
        case emptyName
        case nameTooLong
        /// 같은 이름의 태그가 이미 있다. 그 태그의 id 다.
        case duplicateName(UUID)
        case tooManyTags
        case tooManyOnItem
        case unknownTag
    }

    static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 같은 이름인지 견줄 때의 모양. 앞뒤 공백 · 대소문자 · 한글 조합 방식의 차이는 같은 이름으로 본다.
    static func comparable(_ name: String) -> String { trimmed(name).precomposedStringWithCanonicalMapping.lowercased() }
}

extension VaultContents {
    /// 이름이 같은 태그. 생성 화면이 새로 만들지 않고 이것을 고르게 한다.
    public func tag(named name: String) -> VaultTag? {
        let wanted = VaultTag.comparable(name)
        return tags.first { VaultTag.comparable($0.name) == wanted }
    }

    /// 태그를 만든다. position 을 정하지 않으면 맨 뒤다.
    @discardableResult
    public mutating func createTag(_ name: String, at position: Int? = nil) throws -> VaultTag {
        let name = try checkedTagName(name, except: nil)
        guard tags.count < VaultTag.totalLimit else { throw VaultTag.Rejection.tooManyTags }
        let tag = VaultTag(name: name)
        tags.insert(tag, at: min(max(position ?? tags.count, 0), tags.count))
        return tag
    }

    public mutating func renameTag(id: UUID, to name: String) throws {
        guard let index = tags.firstIndex(where: { $0.id == id }) else { throw VaultTag.Rejection.unknownTag }
        tags[index].name = try checkedTagName(name, except: id)
    }

    /// 태그를 목록의 그 자리로 옮긴다. position 은 옮긴 뒤의 위치다.
    public mutating func moveTag(id: UUID, to position: Int) throws {
        guard let index = tags.firstIndex(where: { $0.id == id }) else { throw VaultTag.Rejection.unknownTag }
        let tag = tags.remove(at: index)
        tags.insert(tag, at: min(max(position, 0), tags.count))
    }

    /// 태그를 지우고 모든 항목에서 뗀다. 항목은 남는다.
    public mutating func deleteTag(id: UUID) {
        tags.removeAll { $0.id == id }
        for index in items.indices { items[index].tagIDs.removeAll { $0 == id } }
    }

    private func checkedTagName(_ name: String, except id: UUID?) throws -> String {
        let name = VaultTag.trimmed(name)
        guard !name.isEmpty else { throw VaultTag.Rejection.emptyName }
        guard name.count <= VaultTag.nameLimit else { throw VaultTag.Rejection.nameTooLong }
        if let same = tag(named: name), same.id != id { throw VaultTag.Rejection.duplicateName(same.id) }
        return name
    }

    /// 저장할 항목의 태그: 없는 태그와 겹친 것을 버린다. 편집하는 사이 태그가 지워졌을 수 있다.
    /// 상한을 넘으면 거부하되, 이미 넘게 저장된 항목은 늘리지 않는 한 고칠 수 있다.
    func checkedTagIDs(_ item: VaultItem) throws -> [UUID] {
        var seen: Set<UUID> = []
        let known = Set(tags.map(\.id))
        let kept = item.tagIDs.filter { known.contains($0) && seen.insert($0).inserted }
        guard kept.count <= max(VaultTag.perItemLimit, self.item(id: item.id)?.tagIDs.count ?? 0) else { throw VaultTag.Rejection.tooManyOnItem }
        return kept
    }

    /// 항목의 태그를 태그 순서대로.
    public func tags(of item: VaultItem) -> [VaultTag] {
        let ids = Set(item.tagIDs)
        return tags.filter { ids.contains($0.id) }
    }
}

/// 태그 순서로 정렬한 목록의 묶음 하나. 항목은 순서가 가장 앞선 태그의 묶음에 한 번만 들어간다. 태그 없는 항목은 맨 끝이다.
public struct TagGroup: Equatable, Identifiable {
    /// nil 이면 태그 없는 항목이다.
    public let tag: VaultTag?
    public let items: [VaultItem]

    public var id: String { tag?.id.uuidString ?? "" }

    /// 항목을 (가장 앞선 태그의 위치, 이름)으로 정렬해 묶는다. 태그 위치를 한 번 적어 두고 항목마다 가장 앞선 것만 찾는다.
    public static func make(_ items: [VaultItem], tags: [VaultTag]) -> [TagGroup] {
        var rank: [UUID: Int] = [:]
        for (position, tag) in tags.enumerated() { rank[tag.id] = position }
        var buckets = [[VaultItem]](repeating: [], count: tags.count + 1)
        for item in items {
            var best = tags.count
            for id in item.tagIDs { if let position = rank[id], position < best { best = position } }
            buckets[best].append(item)
        }
        return buckets.enumerated().compactMap { position, bucket in
            guard !bucket.isEmpty else { return nil }
            return TagGroup(tag: position < tags.count ? tags[position] : nil, items: sortedByName(bucket))
        }
    }

    /// 화면에 보이는 이름순. 같으면 원래 순서다.
    private static func sortedByName(_ items: [VaultItem]) -> [VaultItem] {
        items.enumerated().map { (label: ItemLabel.text($0.element), offset: $0.offset, item: $0.element) }.sorted { lhs, rhs in
            let order = lhs.label.localizedStandardCompare(rhs.label)
            return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
        }.map(\.item)
    }
}

/// 등록 · 수정 화면의 태그 입력 (#1571): 친 글자로 있는 태그를 고르거나 새로 만든다.
public struct TagInput: Equatable {
    /// 고를 수 있는 태그. 이미 붙인 것은 빠지고 태그 순서대로다.
    public let suggestions: [VaultTag]
    /// 새로 만들 수 있는 이름. 같은 이름의 태그가 있거나 만들 수 없으면 nil 이다.
    public let creatable: String?
    /// Return 을 눌렀을 때 붙일 있는 태그. 친 이름과 같은 태그다.
    public let exact: VaultTag?
    /// 붙이거나 만들지 못하는 이유.
    public let notice: String?

    public init(_ text: String, tags: [VaultTag], attached: [UUID]) {
        let wanted = VaultTag.comparable(text), trimmed = VaultTag.trimmed(text)
        let same = tags.first { VaultTag.comparable($0.name) == wanted }
        suggestions = tags.filter { !attached.contains($0.id) && (wanted.isEmpty || VaultTag.comparable($0.name).contains(wanted)) }
        exact = same.flatMap { attached.contains($0.id) ? nil : $0 }
        let full = attached.count >= VaultTag.perItemLimit
        if full {
            notice = VaultTag.Rejection.tooManyOnItem.text
        } else if let same, attached.contains(same.id) {
            notice = "「\(same.name)」 태그는 이미 붙어 있습니다"
        } else if trimmed.count > VaultTag.nameLimit {
            notice = VaultTag.Rejection.nameTooLong.text
        } else if same == nil, !trimmed.isEmpty, tags.count >= VaultTag.totalLimit {
            notice = VaultTag.Rejection.tooManyTags.text
        } else {
            notice = nil
        }
        creatable = same == nil && !trimmed.isEmpty && notice == nil ? trimmed : nil
    }
}

extension VaultTag.Rejection {
    /// 화면에 보이는 이유.
    public var text: String {
        switch self {
        case .emptyName: return "태그 이름을 넣어 주세요"
        case .nameTooLong: return "태그 이름은 \(VaultTag.nameLimit)자까지입니다"
        case .duplicateName: return "같은 이름의 태그가 있습니다"
        case .tooManyTags: return "태그는 \(VaultTag.totalLimit)개까지입니다. 쓰지 않는 태그를 정리한 뒤 만들어 주세요"
        case .tooManyOnItem: return "항목 하나에 태그는 \(VaultTag.perItemLimit)개까지입니다"
        case .unknownTag: return "태그가 없습니다. 화면을 다시 열어 주세요"
        }
    }
}

extension VaultContents {
    /// 목록에서 바로 고친 이름을 저장한다 (#1571). 이름만 바꾸고 나머지는 그대로다.
    public mutating func renameItem(id: UUID, to name: String) throws {
        guard let index = items.firstIndex(where: { $0.id == id && $0.deletionRequestedAt == nil }) else { throw ValueRejection.unknownItem }
        var item = items[index]
        item.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.name.isEmpty else { throw VaultItem.Rejection.emptyName }
        items[index] = item
    }
}
