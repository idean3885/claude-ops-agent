import Foundation

/// 항목 선택 창에서 키가 하는 일 (#1421, #1466).
public enum PickerAction: Equatable {
    /// 항목 목록: 고른 항목을 입력 순서대로 입력한다. 칸 목록: 고른 칸 동작(입력 · 복사)을 한다.
    case choose
    /// 항목 목록에서 고른 항목의 칸 목록으로 들어간다.
    case openFields
    /// 칸 목록이면 항목 목록으로 돌아가고, 항목 목록이면 닫는다.
    case back
    case move(Int)
    /// 검색 칸이 그대로 처리한다(타이핑 검색).
    case none
}

/// 칸 하나에 대한 동작. 칸 목록에는 칸마다 입력 · 복사 두 줄이 있다.
public enum FieldAction: Equatable {
    case type(fieldName: String)
    case copy(fieldName: String)

    public var label: String {
        switch self {
        case .type(let fieldName): return "\(fieldName) 입력"
        case .copy(let fieldName): return "\(fieldName) 복사"
        }
    }
}

/// 항목 선택 창의 조작 흐름 (#1421, #1466).
/// Enter 는 고른 항목을 입력 순서대로 입력한다. 칸 하나만 입력 · 복사하려면 Tab 으로 칸 목록을 연다.
/// 수정 키로 나누는 동작은 화면에 드러나지 않아 두지 않는다.
public enum PickerFlow {
    /// 검색 칸이 받은 표준 동작 이름 → 할 일. 수정 키는 보지 않는다.
    public static func action(for selector: String) -> PickerAction {
        switch selector {
        case "insertNewline:", "insertLineBreak:", "insertNewlineIgnoringFieldEditor:": return .choose
        case "insertTab:": return .openFields
        case "cancelOperation:", "insertBacktab:": return .back
        case "moveDown:": return .move(1)
        case "moveUp:": return .move(-1)
        default: return .none
        }
    }

    /// 목록 순서: 앞 앱이 데스크톱 도구 목적지와 번들 ID 가 같으면 그 항목들을 위에 둔다. 나머지는 환경 → 이름 순서다.
    public static func ordered(_ items: [VaultItem], frontBundleID: String?) -> [VaultItem] {
        let sorted = VaultContents(items: items, values: [], pending: []).sortedItems
        guard let frontBundleID else { return sorted }
        let matches: (VaultItem) -> Bool = {
            if case .tool(let bundleID, _) = $0.destination { return bundleID == frontBundleID }
            return false
        }
        return sorted.filter(matches) + sorted.filter { !matches($0) }
    }

    /// 검색: 환경 · 이름 · 목적지 표시에 검색어가 들어 있는 항목. 목적지는 줄에 보이지 않아도 찾는다.
    /// 대소문자는 보지 않는다. 값은 검색하지 않는다.
    public static func filter(_ items: [VaultItem], query: String) -> [VaultItem] {
        let needle = query.lowercased()
        guard !needle.isEmpty else { return items }
        return items.filter { item in
            [item.environment, item.name, item.destination.label].contains { $0.lowercased().contains(needle) }
        }
    }

    /// 목록 한 줄. 북마크처럼 환경 · 이름만 보인다. 목적지는 덧붙이지 않는다 (#1472).
    public static func label(_ item: VaultItem) -> String {
        item.environment.isEmpty ? item.name : "\(item.environment) · \(item.name)"
    }

    /// 칸 목록. 칸 순서대로 입력 · 복사 두 줄씩이다. 파일 키는 타이핑 · 복사하지 않아 목록에 없다 (#1479).
    public static func fieldActions(_ item: VaultItem) -> [FieldAction] {
        item.fields.filter { !$0.isFile }.flatMap { [FieldAction.type(fieldName: $0.name), .copy(fieldName: $0.name)] }
    }
}
