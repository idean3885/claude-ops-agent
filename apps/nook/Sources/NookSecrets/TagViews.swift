import NookCore
import NookDesign
import NookUI
import SwiftUI

/// 태그 화면이 부르는 동작 (#1571). 금고에 바로 저장하고, 못 했으면 이유를 돌려준다.
struct TagActions {
    /// 이름과 순서(nil 이면 맨 뒤). 만든 태그를 돌려준다.
    let create: (String, Int?) -> Result<VaultTag, TagFailure>
    let rename: (UUID, String) -> TagFailure?
    let move: (UUID, Int) -> TagFailure?
    let delete: (UUID) -> TagFailure?
}

struct TagFailure: Error { let text: String }

extension Result {
    var failure: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}

/// 태그 순서 편집과 적용된 목록 미리 보기. 태그 관리와 「새 태그 → 순서 설정」이 같이 쓴다.
/// 왼쪽에서 끌거나 위아래 버튼으로 옮기면 오른쪽 목록이 바로 그 순서로 바뀐다.
struct TagOrderEditor<Trailing: View>: View {
    let tags: [VaultTag]
    let items: [VaultItem]
    /// 눈에 띄게 할 태그(지금 만드는 태그).
    var highlighted: UUID?
    /// 옮길 수 있는 태그. nil 이면 모두다. 새 태그를 만들 때는 그 태그만 옮긴다.
    var movable: UUID?
    let move: (UUID, Int) -> Void
    @ViewBuilder let trailing: (VaultTag) -> Trailing

    /// 태그가 많으면 이 안에서 스크롤한다. 50개를 다 펼치면 윈도우가 화면을 넘는다.
    private static var scrollsOver: Int { 6 }
    private static var height: CGFloat { 280 }

    var body: some View {
        if tags.count > Self.scrollsOver {
            ScrollArea { columns }.frame(height: Self.height)
        } else {
            columns
        }
    }

    private var columns: some View {
        HStack(alignment: .top, spacing: Space.card) {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text("순서").textStyle(.note)
                ForEach(Array(tags.enumerated()), id: \.element.id) { position, tag in row(tag, position) }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            TagPreview(tags: tags, groups: TagGroup.make(items, tags: tags))
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func row(_ tag: VaultTag, _ position: Int) -> some View {
        HStack(spacing: Space.tight) {
            Text("\(position + 1)").textStyle(.note).monospacedDigit().frame(width: Column.symbol, alignment: .trailing)
            Text(tag.name).textStyle(.emphasis).lineLimit(1).truncationMode(.middle).help(tag.name)
            Spacer()
            trailing(tag)
            if movable == nil || movable == tag.id {
                IconButton(.moveUp, help: "앞 순서로") { move(tag.id, position - 1) }.disabled(position == 0)
                IconButton(.moveDown, help: "뒤 순서로") { move(tag.id, position + 1) }.disabled(position == tags.count - 1)
            }
        }
        .padding(.horizontal, Space.hairline)
        .background(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous)
            .fill(tag.id == highlighted ? Palette.selectedFill : Color.clear))
        .contentShape(Rectangle())
        .draggable(tag.id.uuidString)
        .dropDestination(for: String.self) { dropped, _ in
            guard let id = dropped.first.flatMap(UUID.init(uuidString:)), id != tag.id, movable == nil || movable == id else { return false }
            move(id, position)
            return true
        }
    }
}

/// 태그 순서를 적용한 금고 목록의 축소판. 묶음마다 앞의 몇 개만 보인다.
/// 항목은 가장 앞선 태그에만 묶여, 붙인 항목이 있어도 비는 태그가 있다. 목록에서는 안 보이는 그 자리도 여기서는 보인다.
private struct TagPreview: View {
    let tags: [VaultTag]
    let groups: [TagGroup]
    private static let shown = 3

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text("적용된 목록").textStyle(.note)
            ForEach(tags) { tag in section(tag.name, groups.first { $0.tag == tag }?.items ?? []) }
            if let rest = groups.first(where: { $0.tag == nil }) { section("태그 없음", rest.items) }
        }
    }

    @ViewBuilder
    private func section(_ name: String, _ items: [VaultItem]) -> some View {
        Text(name).textStyle(.subsectionTitle)
        Text(items.isEmpty ? "여기에 묶이는 항목 없음" : summary(items)).textStyle(.fine).lineLimit(2).padding(.leading, Space.group)
    }

    private func summary(_ items: [VaultItem]) -> String {
        let names = items.prefix(Self.shown).map(ItemLabel.text).joined(separator: ", ")
        return items.count > Self.shown ? "\(names) 외 \(items.count - Self.shown)개" : names
    }
}

/// 등록 · 수정 화면의 태그 줄. 있는 태그는 고르고, 없는 태그는 이름만 치고 Return 으로 만든다.
/// 순서를 정하고 싶을 때만 「순서 설정」을 펼친다.
struct TagPicker: View {
    let tags: [VaultTag]
    /// 지금 편집하는 항목을 뺀 나머지. 미리 보기에 쓴다.
    let items: [VaultItem]
    let itemName: String
    @Binding var attached: [UUID]
    let actions: TagActions
    @State private var text = ""
    @State private var expanded = false
    /// 펼쳐서 정한 새 태그의 자리.
    @State private var position: Int?
    @State private var failure: String?
    /// 미리 보기에서 아직 만들지 않은 태그를 나타내는 자리 표시.
    @State private var draftID = UUID()

    private static let suggested = 12

    private var input: TagInput { TagInput(text, tags: tags, attached: attached) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            if !attached.isEmpty {
                WrapLayout {
                    ForEach(tags.filter { attached.contains($0.id) }) { tag in
                        TagChip(tag.name, remove: { attached.removeAll { $0 == tag.id } })
                    }
                }
            }
            TextField("태그 이름을 넣고 Return", text: $text)
                .onSubmit(submit)
                .onChange(of: text) { _ in failure = nil }
            if !input.suggestions.isEmpty, attached.count < VaultTag.perItemLimit {
                WrapLayout {
                    ForEach(input.suggestions.prefix(Self.suggested)) { tag in TagChip(tag.name, help: "이 태그 붙이기", tap: { attach(tag) }) }
                    if input.suggestions.count > Self.suggested {
                        Text("외 \(input.suggestions.count - Self.suggested)개 · 이름을 치면 찾습니다").textStyle(.fine)
                    }
                }
            }
            if let name = input.creatable { creation(name) }
            if let notice = failure ?? (text.isEmpty ? nil : input.notice) { Text(notice).textStyle(.warning) }
        }
    }

    @ViewBuilder
    private func creation(_ name: String) -> some View {
        HStack(spacing: Space.row) {
            Button("「\(name)」 만들기", action: submit).buttonKind(.secondary)
            Button { expanded.toggle() } label: {
                Label("순서 설정", systemImage: (expanded ? ActionIcon.moveUp : .moveDown).rawValue).textStyle(.note).textButtonInset()
            }
            .buttonStyle(.plain)
            .textButtonHover()
            .help("정하지 않으면 맨 뒤 순서로 만듭니다")
        }
        if expanded {
            let place = min(position ?? tags.count, tags.count)
            let planned: [VaultTag] = Array(tags[..<place]) + [VaultTag(id: draftID, name: name)] + Array(tags[place...])
            TagOrderEditor(tags: planned, items: previewItems, highlighted: draftID, movable: draftID,
                           move: { _, to in position = min(max(to, 0), tags.count) }, trailing: { _ in EmptyView() })
        }
    }

    /// 지금 편집하는 항목에 새 태그를 붙인 모습으로 미리 보인다.
    private var previewItems: [VaultItem] {
        items + [VaultItem(environment: "", name: itemName.isEmpty ? "이 항목" : itemName, destination: .none, fields: [], inputOrder: [],
                           tagIDs: attached + [draftID])]
    }

    private func attach(_ tag: VaultTag) {
        guard attached.count < VaultTag.perItemLimit else { return }
        attached.append(tag.id)
        text = ""
    }

    private func submit() {
        if let tag = input.exact { return attach(tag) }
        guard let name = input.creatable else { return }
        switch actions.create(name, expanded ? position : nil) {
        case .success(let tag):
            attached.append(tag.id)
            text = ""
            position = nil
            expanded = false
        case .failure(let reason): failure = reason.text
        }
    }
}

/// 금고 설정의 태그 관리: 순서 · 이름 · 삭제 · 만들기. 바꾸면 바로 저장된다.
struct TagSectionView: View {
    let tags: [VaultTag]
    let items: [VaultItem]
    let actions: TagActions
    @State private var newName = ""
    @State private var renaming: UUID?
    @State private var renamed = ""
    @State private var deleting: VaultTag?
    @State private var failure: String?

    var body: some View {
        GlassCard {
            HStack {
                SectionTitle(SettingsSection.tags.title)
                Spacer()
                Text("\(tags.count) / \(VaultTag.totalLimit)").textStyle(.note).monospacedDigit()
            }
            Text("항목 목록은 이 순서로 묶입니다. 끌거나 화살표로 옮기세요").textStyle(.fine)
            if !tags.isEmpty {
                TagOrderEditor(tags: tags, items: items, highlighted: renaming, move: { id, to in failure = actions.move(id, to)?.text }) { tag in
                    IconButton(.detail, help: "이름 바꾸기") { renaming = tag.id; renamed = tag.name; deleting = nil }
                    IconButton(.delete, help: "태그 삭제: 항목은 남습니다") { deleting = tag; renaming = nil }
                }
            }
            if let id = renaming {
                HStack(spacing: Space.row) {
                    TextField("태그 이름", text: $renamed).onSubmit { rename(id) }
                    Button("바꾸기") { rename(id) }.buttonKind(.secondary)
                    Button("취소") { renaming = nil }.buttonKind(.secondary)
                }
            }
            if let tag = deleting {
                HStack(spacing: Space.row) {
                    Text("「\(tag.name)」 태그를 항목 \(items.filter { $0.tagIDs.contains(tag.id) }.count)개에서 뗍니다. 항목은 남습니다")
                        .textStyle(.warning).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("삭제") { failure = actions.delete(tag.id)?.text; deleting = nil }.buttonKind(.secondary)
                    Button("취소") { deleting = nil }.buttonKind(.secondary)
                }
            }
            HStack(spacing: Space.row) {
                TextField("새 태그 이름", text: $newName).onSubmit(create)
                Button("만들기", action: create).buttonKind(.secondary)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let failure { Text(failure).textStyle(.warning) }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func create() {
        guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        switch actions.create(newName, nil) {
        case .success: newName = ""; failure = nil
        case .failure(let reason): failure = reason.text
        }
    }

    private func rename(_ id: UUID) {
        failure = actions.rename(id, renamed)?.text
        if failure == nil { renaming = nil }
    }
}
