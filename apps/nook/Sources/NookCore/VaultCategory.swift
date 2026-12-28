import Foundation

/// 카테고리 (ADR-0064, #1576): 항목을 묶는 상위 · 하위 2단계. 항목은 카테고리 하나에만 들어간다.
/// 순서는 금고의 카테고리 목록(VaultContents.categories)에서 같은 단계끼리의 앞뒤이고 번호를 저장하지 않는다.
/// 항목은 카테고리의 id 만 가져, 이름을 바꾸거나 순서를 옮겨도 항목은 그대로다.
public struct VaultCategory: Equatable, Codable, Identifiable {
    public let id: UUID
    public internal(set) var name: String
    /// 상위 카테고리의 id. nil 이면 이 카테고리가 상위다. 하위의 하위는 만들지 못한다.
    public let parentID: UUID?

    public init(id: UUID = UUID(), name: String, parentID: UUID? = nil) {
        self.id = id
        self.name = name
        self.parentID = parentID
    }

    /// 금고 목록의 속도를 지키는 제한 (ADR-0064). 상위와 하위를 함께 센다. 넘는 것을 새로 만들지 못할 뿐, 이미 저장된 것은 지우지 않는다.
    public static let totalLimit = 100
    public static let nameLimit = 30

    public enum Rejection: Error, Equatable {
        case emptyName
        case nameTooLong
        /// 같은 자리에 같은 이름이 이미 있다. 그 카테고리의 id 다.
        case duplicateName(UUID)
        case tooMany
        /// 하위 카테고리 아래에는 만들지 못한다.
        case tooDeep
        case unknown

        /// 화면에 보이는 이유.
        public var text: String {
            switch self {
            case .emptyName: return "카테고리 이름을 넣어 주세요"
            case .nameTooLong: return "카테고리 이름은 \(VaultCategory.nameLimit)자까지입니다"
            case .duplicateName: return "같은 이름의 카테고리가 있습니다"
            case .tooMany: return "카테고리는 \(VaultCategory.totalLimit)개까지입니다. 쓰지 않는 카테고리를 정리한 뒤 만들어 주세요"
            case .tooDeep: return "카테고리는 상위 · 하위 2단계까지입니다"
            case .unknown: return "카테고리가 없습니다. 화면을 다시 열어 주세요"
            }
        }
    }

    static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 같은 이름인지 견줄 때의 모양. 앞뒤 공백 · 대소문자 · 한글 조합 방식의 차이는 같은 이름으로 본다.
    static func comparable(_ name: String) -> String { trimmed(name).precomposedStringWithCanonicalMapping.lowercased() }
}

extension Array where Element == VaultCategory {
    /// 그 상위의 하위 카테고리를 순서대로. nil 이면 상위 카테고리들이다.
    public func under(_ parentID: UUID?) -> [VaultCategory] { filter { $0.parentID == parentID } }

    /// 같은 자리의 같은 이름. 화면이 새로 만들지 않고 이것을 선택하게 한다. 서로 다른 상위의 하위끼리는 이름이 같아도 된다.
    public func named(_ name: String, under parentID: UUID?) -> VaultCategory? {
        let wanted = VaultCategory.comparable(name)
        return first { $0.parentID == parentID && VaultCategory.comparable($0.name) == wanted }
    }

    /// 「상위 › 하위」. 카테고리가 없으면 nil 이다.
    public func path(of id: UUID?) -> String? {
        guard let category = first(where: { $0.id == id }) else { return nil }
        guard let parent = first(where: { $0.id == category.parentID }) else { return category.name }
        return "\(parent.name) › \(category.name)"
    }

    /// 명령에서 항목 앞에 붙는 「상위/하위」. 카테고리가 없으면 nil 이다 (#1579).
    func commandPath(of id: UUID?) -> String? {
        guard let category = first(where: { $0.id == id }) else { return nil }
        guard let parent = first(where: { $0.id == category.parentID }) else { return category.name }
        return "\(parent.name)/\(category.name)"
    }

    /// 카테고리가 바뀐 뒤에 항목이 있을 자리. 지워졌으면 상위로, 상위도 없으면 카테고리가 없어진다.
    /// 열어 둔 편집 화면이 지운 하위를 가리킨 채 저장하면, 상위로 올라가야 할 항목의 카테고리가 없어진다.
    public func place(of id: UUID?, after changed: [VaultCategory]) -> UUID? {
        guard let category = first(where: { $0.id == id }) else { return nil }
        return [category.id, category.parentID].compactMap { $0 }.first { id in changed.contains { $0.id == id } }
    }

    /// 같은 단계 안에서 position 번째 앞에 넣는다. 넘치면 맨 뒤다.
    public func inserting(_ category: VaultCategory, at position: Int?) -> [VaultCategory] {
        var result = self
        let siblings = indices.filter { self[$0].parentID == category.parentID }
        let place = Swift.max(position ?? siblings.count, 0)
        result.insert(category, at: place < siblings.count ? siblings[place] : count)
        return result
    }
}

extension VaultContents {
    /// 에이전트에 보이고 에이전트가 되넘기는 이름. 카테고리가 있으면 「상위/하위/이름」, 없으면 「환경/이름」이다 (#1579).
    /// 편집 화면에는 환경 칸이 없어 이름이 같은 항목은 카테고리로만 구분된다.
    func agentReference(of item: VaultItem) -> String {
        categories.commandPath(of: item.categoryID).map { "\($0)/\(item.reference)" } ?? item.reference
    }

    /// 카테고리를 만든다. parentID 가 nil 이면 상위, position 이 nil 이면 같은 단계의 맨 뒤다.
    @discardableResult
    public mutating func createCategory(_ name: String, under parentID: UUID? = nil, at position: Int? = nil) throws -> VaultCategory {
        if let parentID {
            guard let parent = categories.first(where: { $0.id == parentID }) else { throw VaultCategory.Rejection.unknown }
            guard parent.parentID == nil else { throw VaultCategory.Rejection.tooDeep }
        }
        let name = try checkedCategoryName(name, under: parentID, except: nil)
        guard categories.count < VaultCategory.totalLimit else { throw VaultCategory.Rejection.tooMany }
        let category = VaultCategory(name: name, parentID: parentID)
        categories = categories.inserting(category, at: position)
        return category
    }

    public mutating func renameCategory(id: UUID, to name: String) throws {
        guard let index = categories.firstIndex(where: { $0.id == id }) else { throw VaultCategory.Rejection.unknown }
        categories[index].name = try checkedCategoryName(name, under: categories[index].parentID, except: id)
    }

    /// 같은 단계 안에서 옮긴다. position 은 옮긴 뒤의 위치다.
    public mutating func moveCategory(id: UUID, to position: Int) throws {
        guard let index = categories.firstIndex(where: { $0.id == id }) else { throw VaultCategory.Rejection.unknown }
        let category = categories.remove(at: index)
        categories = categories.inserting(category, at: position)
    }

    /// 카테고리를 지운다. 항목은 남는다. 하위를 지우면 항목은 상위로 올라가고, 상위를 지우면 하위도 함께 지워지고 항목은 카테고리가 없어진다.
    public mutating func deleteCategory(id: UUID) {
        guard let category = categories.first(where: { $0.id == id }) else { return }
        let removed = Set([id] + categories.under(id).map(\.id))
        categories.removeAll { removed.contains($0.id) }
        for index in items.indices where items[index].categoryID.map(removed.contains) == true { items[index].categoryID = category.parentID }
    }

    private func checkedCategoryName(_ name: String, under parentID: UUID?, except id: UUID?) throws -> String {
        let name = VaultCategory.trimmed(name)
        guard !name.isEmpty else { throw VaultCategory.Rejection.emptyName }
        guard name.count <= VaultCategory.nameLimit else { throw VaultCategory.Rejection.nameTooLong }
        if let same = categories.named(name, under: parentID), same.id != id { throw VaultCategory.Rejection.duplicateName(same.id) }
        return name
    }

    /// 목록에서 바로 고친 이름을 저장한다 (#1571). 이름만 바꾸고 나머지는 그대로다.
    public mutating func renameItem(id: UUID, to name: String) throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw ValueRejection.unknownItem }
        var item = items[index]
        item.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.name.isEmpty else { throw VaultItem.Rejection.emptyName }
        items[index] = item
    }
}

/// 금고 목록의 묶음 하나. 바로 이 카테고리에 넣은 항목이 먼저 오고 그 아래에 하위 묶음이 온다.
/// 하위 뒤에 두면 상위에만 넣은 항목이 마지막 하위의 것으로 읽힌다 (#1576).
public struct CategorySection: Equatable, Identifiable {
    /// nil 이면 카테고리 없는 항목이다.
    public let category: VaultCategory?
    public let items: [VaultItem]
    public let children: [CategorySection]

    /// 접은 상태를 기억하는 열쇠이기도 하다.
    public var id: String { category?.id.uuidString ?? "none" }
    public var title: String { category?.name ?? "카테고리 없음" }
    /// 하위까지 더한 항목 수. 접었을 때 보인다.
    public var count: Int { children.reduce(items.count) { $0 + $1.items.count } }
    /// 화면에 보이는 순서대로의 항목.
    public var allItems: [VaultItem] { items + children.flatMap(\.items) }

    /// 카테고리 순서대로 묶고 묶음 안은 이름순이다. 카테고리 없는 항목은 맨 끝이다.
    /// 빈 카테고리는 뺀다. 카테고리를 관리하는 화면만 includingEmpty 로 모두 본다.
    public static func make(_ items: [VaultItem], categories: [VaultCategory], includingEmpty: Bool = false) -> [CategorySection] {
        let known = Set(categories.map(\.id))
        let buckets = Dictionary(grouping: items) { item in item.categoryID.flatMap { known.contains($0) ? $0 : nil } }
        func sections(under parentID: UUID?) -> [CategorySection] {
            categories.under(parentID).compactMap { category in
                let section = CategorySection(category: category, items: sortedByName(buckets[category.id] ?? []),
                                              children: parentID == nil ? sections(under: category.id) : [])
                return includingEmpty || section.count > 0 ? section : nil
            }
        }
        let rest = sortedByName(buckets[nil] ?? [])
        return sections(under: nil) + (rest.isEmpty ? [] : [CategorySection(category: nil, items: rest, children: [])])
    }

    /// 화면에 보이는 이름순. 같으면 원래 순서다.
    private static func sortedByName(_ items: [VaultItem]) -> [VaultItem] {
        items.enumerated().map { (label: ItemLabel.text($0.element), offset: $0.offset, item: $0.element) }.sorted { lhs, rhs in
            let order = lhs.label.localizedStandardCompare(rhs.label)
            return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
        }.map(\.item)
    }
}

/// 접은 묶음 (#1576). 다시 열어도 남도록 설정에 글자로 저장한다. 카테고리의 id 만 담고 이름은 담지 않는다.
public struct FoldedSections: RawRepresentable, Equatable {
    private var ids: Set<String>

    public init(rawValue: String) { ids = Set(rawValue.split(separator: ",").map(String.init)) }
    public init() { ids = [] }

    public var rawValue: String { ids.sorted().joined(separator: ",") }

    public func contains(_ section: CategorySection) -> Bool { ids.contains(section.id) }

    public mutating func toggle(_ section: CategorySection) {
        if ids.remove(section.id) == nil { ids.insert(section.id) }
    }
}
