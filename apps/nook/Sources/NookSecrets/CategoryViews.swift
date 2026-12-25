import NookCore
import NookDesign
import NookUI
import SwiftUI

/// 카테고리 화면이 부르는 동작 (#1576). 금고에 바로 저장하고, 못 했으면 이유를 돌려준다.
struct CategoryActions {
    /// 이름 · 상위(nil 이면 상위 카테고리를 만든다) · 순서(nil 이면 맨 뒤). 만든 카테고리를 돌려준다.
    let create: (String, UUID?, Int?) -> Result<VaultCategory, CategoryFailure>
    let rename: (UUID, String) -> CategoryFailure?
    let move: (UUID, Int) -> CategoryFailure?
    let delete: (UUID) -> CategoryFailure?
}

struct CategoryFailure: Error { let text: String }

extension Result {
    var failure: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}

/// 상위 · 하위 카테고리와 그 안의 항목을 목록 순서 그대로 보이고, 끌거나 화살표로 옮긴다. 옮기는 것은 같은 단계 안에서만이다.
/// 카테고리 관리와 「새 카테고리 → 순서 설정」이 같이 쓴다.
struct CategoryTree<Trailing: View>: View {
    let categories: [VaultCategory]
    let items: [VaultItem]
    /// 눈에 띄게 할 카테고리(지금 만들거나 고치는 것).
    var highlighted: UUID?
    /// 옮길 수 있는 카테고리. nil 이면 모두다. 새로 만들 때는 그것만 옮긴다.
    var movable: UUID?
    let move: (UUID, Int) -> Void
    @ViewBuilder let trailing: (VaultCategory) -> Trailing

    /// 많으면 이 안에서 스크롤한다. 다 펼치면 윈도우가 화면을 넘는다.
    private static var scrollsOver: Int { 10 }
    private static var height: CGFloat { 320 }

    var body: some View {
        if categories.count > Self.scrollsOver {
            ScrollArea { tree }.frame(height: Self.height)
        } else {
            tree
        }
    }

    private var tree: some View {
        VStack(alignment: .leading, spacing: Space.hairline) {
            ForEach(CategorySection.make(items, categories: categories, includingEmpty: true)) { section in
                if let parent = section.category {
                    row(parent, section.items)
                    ForEach(section.children) { child in
                        if let category = child.category { row(category, child.items).padding(.leading, Space.screen) }
                    }
                }
            }
        }
    }

    private func row(_ category: VaultCategory, _ items: [VaultItem]) -> some View {
        let siblings = categories.under(category.parentID)
        let position = siblings.firstIndex { $0.id == category.id } ?? 0
        return HStack(spacing: Space.tight) {
            Text(category.name)
                .textStyle(category.parentID == nil ? .categoryTitle : .subcategoryTitle)
                .lineLimit(1).truncationMode(.middle).help(category.name).layoutPriority(1)
            Text(items.map(ItemLabel.text).joined(separator: ", ")).textStyle(.fine).lineLimit(1)
            Spacer()
            trailing(category)
            if movable == nil || movable == category.id {
                IconButton(.moveUp, help: "앞 순서로") { move(category.id, position - 1) }.disabled(position == 0)
                IconButton(.moveDown, help: "뒤 순서로") { move(category.id, position + 1) }.disabled(position == siblings.count - 1)
            }
        }
        .padding(.horizontal, Space.tight)
        .background(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous)
            .fill(category.id == highlighted ? Palette.selectedFill : Color.clear))
        .contentShape(Rectangle())
        .draggable(category.id.uuidString)
        .dropDestination(for: String.self) { dropped, _ in
            guard let id = dropped.first.flatMap(UUID.init(uuidString:)), id != category.id, movable == nil || movable == id,
                  siblings.contains(where: { $0.id == id }) else { return false }
            move(id, position)
            return true
        }
    }
}

/// 등록 · 수정 화면의 카테고리 줄: 상위 › 하위. 있는 것은 메뉴에서 선택하고, 없으면 그 메뉴의 「새로 만들기」로 만든다.
struct CategoryPicker: View {
    let categories: [VaultCategory]
    /// 지금 편집하는 항목을 뺀 나머지. 순서를 정할 때 함께 보인다.
    let items: [VaultItem]
    @Binding var selected: UUID?
    let actions: CategoryActions

    private enum Level { case parent, child }
    @State private var creating: Level?
    @State private var name = ""
    @State private var placing = false
    /// 펼쳐서 정한 새 카테고리의 자리.
    @State private var position: Int?
    @State private var failure: String?
    /// 순서를 정하는 동안 아직 만들지 않은 카테고리를 나타내는 자리 표시.
    @State private var draftID = UUID()

    private var chosen: VaultCategory? { categories.first { $0.id == selected } }
    private var parent: VaultCategory? { chosen.flatMap { child in child.parentID == nil ? child : categories.first { $0.id == child.parentID } } }
    private var child: VaultCategory? { chosen?.parentID == nil ? nil : chosen }
    /// 만들 카테고리의 상위.
    private var creatingUnder: UUID? { creating == .child ? parent?.id : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            HStack(spacing: Space.row) {
                menu(parent?.name ?? "없음", choices: categories.under(nil), level: .parent, none: nil)
                    .help("상위 카테고리")
                if let parent {
                    Text("›").textStyle(.note)
                    menu(child?.name ?? "하위 없음", choices: categories.under(parent.id), level: .child, none: parent.id)
                        .help("「\(parent.name)」의 하위 카테고리")
                }
                Spacer()
            }
            if creating != nil { creation }
            if let failure { Text(failure).textStyle(.warning) }
        }
    }

    private func menu(_ title: String, choices: [VaultCategory], level: Level, none: UUID?) -> some View {
        Menu(title) {
            MenuItem(level == .parent ? "없음" : "하위 없음") { choose(none) }
            Section { ForEach(choices) { choice in MenuItem(choice.name) { choose(choice.id) } } }
            Section { MenuItem("새로 만들기") { begin(level) } }
        }
        .textMenuLook()
    }

    @ViewBuilder
    private var creation: some View {
        HStack(spacing: Space.row) {
            TextField(creating == .child ? "새 하위 카테고리 이름" : "새 상위 카테고리 이름", text: $name)
                .onSubmit(submit)
                .onChange(of: name) { _ in failure = nil }
            Button("만들기", action: submit).buttonKind(.secondary).disabled(typed.isEmpty)
            Button { placing.toggle() } label: {
                Label("순서 설정", systemImage: (placing ? ActionIcon.moveUp : .moveDown).rawValue).textStyle(.note).textButtonInset()
            }
            .buttonStyle(.plain)
            .textButtonHover()
            .help("정하지 않으면 맨 뒤 순서로 만듭니다")
            IconButton(.remove, help: "만들지 않기", action: end)
        }
        if placing {
            CategoryTree(categories: categories.inserting(VaultCategory(id: draftID, name: typed.isEmpty ? "새 카테고리" : typed, parentID: creatingUnder), at: position),
                         items: items, highlighted: draftID, movable: draftID, move: { _, to in position = to }, trailing: { _ in EmptyView() })
        }
    }

    private var typed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func choose(_ id: UUID?) {
        selected = id
        end()
    }

    private func begin(_ level: Level) {
        end()
        creating = level
    }

    private func end() {
        creating = nil
        name = ""
        placing = false
        position = nil
        failure = nil
    }

    /// 같은 이름이 이미 있으면 새로 만들지 않고 그것을 선택한다.
    private func submit() {
        guard !typed.isEmpty else { return }
        if let same = categories.named(typed, under: creatingUnder) { return choose(same.id) }
        switch actions.create(typed, creatingUnder, placing ? position : nil) {
        case .success(let made): choose(made.id)
        case .failure(let reason): failure = reason.text
        }
    }
}

/// 금고 설정의 카테고리 관리: 순서 · 이름 · 삭제 · 만들기. 바꾸면 바로 저장된다.
struct CategorySettingsView: View {
    let categories: [VaultCategory]
    let items: [VaultItem]
    let actions: CategoryActions

    private enum Editing: Equatable {
        case adding(under: VaultCategory?)
        case renaming(VaultCategory)
        case deleting(VaultCategory)

        var id: UUID? {
            switch self {
            case .adding(let parent): return parent?.id
            case .renaming(let category), .deleting(let category): return category.id
            }
        }
    }

    @State private var editing: Editing?
    @State private var name = ""
    @State private var failure: String?

    var body: some View {
        GlassCard {
            HStack {
                SectionTitle(SettingsSection.categories.title)
                Spacer()
                Text("\(categories.count) / \(VaultCategory.totalLimit)").textStyle(.note).monospacedDigit()
                IconButton(.add, help: "상위 카테고리 만들기") { begin(.adding(under: nil)) }
            }
            Text("항목 목록은 이 순서로 묶입니다. 같은 단계 안에서 끌거나 화살표로 옮기세요").textStyle(.fine)
            CategoryTree(categories: categories, items: items, highlighted: editing?.id, move: { id, to in failure = actions.move(id, to)?.text }) { category in
                if category.parentID == nil {
                    IconButton(.add, help: "「\(category.name)」 아래에 하위 카테고리 만들기") { begin(.adding(under: category)) }
                }
                IconButton(.detail, help: "이름 바꾸기") { begin(.renaming(category), name: category.name) }
                IconButton(.delete, help: "카테고리 삭제: 항목은 남습니다") { begin(.deleting(category)) }
            }
            if let editing { editor(editing) }
            if let failure { Text(failure).textStyle(.warning) }
        }
        .textFieldStyle(.roundedBorder)
    }

    @ViewBuilder
    private func editor(_ editing: Editing) -> some View {
        switch editing {
        case .adding(let parent):
            nameRow(parent.map { "「\($0.name)」의 새 하위 카테고리" } ?? "새 상위 카테고리", button: "만들기") {
                finish(actions.create(name, parent?.id, nil).failure)
            }
        case .renaming(let category):
            nameRow("카테고리 이름", button: "바꾸기") { finish(actions.rename(category.id, name)) }
        case .deleting(let category):
            HStack(spacing: Space.row) {
                Text(notice(deleting: category)).textStyle(.warning).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("삭제") { finish(actions.delete(category.id)) }.buttonKind(.secondary)
                Button("취소") { self.editing = nil }.buttonKind(.secondary)
            }
        }
    }

    private func nameRow(_ prompt: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: Space.row) {
            TextField(prompt, text: $name).onSubmit(action)
            Button(button, action: action).buttonKind(.secondary).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("취소") { editing = nil }.buttonKind(.secondary)
        }
    }

    /// 항목은 지워지지 않고 어디로 가는지 알린다.
    private func notice(deleting category: VaultCategory) -> String {
        let children = categories.under(category.id)
        let count = items.filter { item in item.categoryID == category.id || children.contains { $0.id == item.categoryID } }.count
        if let parent = categories.first(where: { $0.id == category.parentID }) {
            return "「\(category.name)」 카테고리를 지웁니다. 항목 \(count)개는 「\(parent.name)」으로 올라갑니다"
        }
        return "「\(category.name)」 카테고리를 지웁니다." + (children.isEmpty ? "" : " 하위 \(children.count)개도 함께 지웁니다.") + " 항목 \(count)개는 카테고리 없이 남습니다"
    }

    private func begin(_ editing: Editing, name: String = "") {
        self.editing = editing
        self.name = name
        failure = nil
    }

    private func finish(_ failure: CategoryFailure?) {
        self.failure = failure?.text
        if failure == nil { editing = nil }
    }
}
