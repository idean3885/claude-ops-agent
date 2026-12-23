import NookCore
import NookUI
import SwiftUI

/// 금고에 닿을 수 있는가. 금고 윈도우를 여는 것만으로 Touch ID 를 묻지 않는다.
enum VaultAccess: Equatable {
    case missing
    case locked
    /// 등록된 지문이 바뀌어 보안 칩 키가 무효다. 복구 코드로만 연다.
    case needsRecovery
    case unlocked
    /// 열렸지만 목록을 읽지 못했다.
    case unreadable
}

/// 금고 윈도우의 항목 목록 한 줄 (#1485). 할 수 있는 일은 모두 버튼으로 보인다: 입력 · 상세 · 수정 · 삭제(#1552).
/// 줄 자체는 누르지 않는다. 이름만 두 번 누르면 그 자리에서 고친다 (#1571). 「입력」 버튼이 보이면 사람은 줄을 눌러 볼 생각을 하지 않아, 상세로 가는 길이 숨는다.
/// 삭제 버튼 자리는 하나이고, 지우면 같은 자리 · 같은 폭의 「복구」가 된다. 삭제 예정 줄은 흐리게 남은 시간을 보인다.
struct ItemListLine: View {
    let row: ItemListRow
    let open: (UUID) -> Void
    let type: (UUID) -> Void
    let delete: (UUID) -> Void
    let restore: (UUID) -> Void
    /// 고치는 중인 이름. 이 줄이 아니면 nil 이다.
    let draftName: Binding<String>?
    let renaming: NameEditing
    let filter: (VaultTag) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        if let draftName {
            // 이름을 고치는 동안은 입력이 먼저다. 윈도우가 좁아 입력란이 작아지면 버튼을 덮고 줄 끝까지 넓힌다.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.row) {
                    nameField(draftName).frame(minWidth: Column.rename, maxWidth: .infinity)
                    buttons
                }
                nameField(draftName)
            }
        } else {
            HStack(spacing: Space.row) {
                summary
                buttons
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        inputButton
        detailButton
        slotButton
    }

    private func nameField(_ name: Binding<String>) -> some View {
        TextField("이름", text: name)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { focused = true }
            .onSubmit(renaming.commit)
            .onChange(of: focused) { if !$0 { renaming.cancel() } }
    }

    /// 줄에서 동작 버튼을 뺀 나머지: 이름 · 남은 시간, 로그인 항목이면 그 아래 URL (#1564).
    private var summary: some View {
        VStack(alignment: .leading, spacing: Space.hairline) {
            title
            if let url = row.url {
                Text(url)
                    .textStyle(.fine)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(row.isPendingDeletion ? Emphasis.pending : 1)
                    .truncationTip(url, style: .fine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.tight)
        .padding(.vertical, Space.hairline)
    }

    private var title: some View {
        HStack(spacing: Space.row) {
            if !row.tags.isEmpty { tags.layoutPriority(1) }
            Text(row.label)
                .textStyle(.emphasis)
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(row.isPendingDeletion ? Emphasis.pending : 1)
                .truncationTip(row.label, style: .emphasis)
                .onTapGesture(count: 2) { if !row.isPendingDeletion { renaming.begin(row.id) } }
                .accessibilityAction(named: "이름 바꾸기") { renaming.begin(row.id) }
            if let remaining = row.remainingText {
                Text(remaining)
                    .textStyle(.fine)
                    .fixedSize()
            }
        }
    }

    /// 태그가 이름보다 앞이다 (#1571). 사람은 태그와 겹치는 말을 빼고 이름을 지어, 태그부터 읽어야 이름이 무엇인지 안다.
    /// 자리가 모자라면 이름을 줄인다(마우스를 올리면 전체가 보인다). 태그만으로도 한 줄을 넘을 때만 개수로 줄인다.
    private var tags: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.tight) {
                ForEach(row.tags) { tag in TagChip(tag.name, help: "「\(tag.name)」 태그의 항목만 보기", tap: { filter(tag) }) }
            }
            TagChip("+\(row.tags.count)").help(row.tags.map(\.name).joined(separator: ", "))
        }
    }

    @ViewBuilder
    private var inputButton: some View {
        if row.input != .hidden {
            IconButton(.input, help: InputButton.help) { type(row.id) }
        }
    }

    /// 조회 화면(필드별 복사 · 「수정」)을 연다. 삭제 예정 줄에는 없다.
    @ViewBuilder
    private var detailButton: some View {
        if !row.isPendingDeletion {
            IconButton(.detail, help: "상세 · 수정") { open(row.id) }
        }
    }

    /// 삭제 · 복구가 같은 자리에 번갈아 선다. 흐리게 하는 것은 이름뿐이라 「복구」는 또렷하다.
    @ViewBuilder
    private var slotButton: some View {
        switch row.slot {
        case .delete:
            IconButton(.delete, help: "삭제: 10분 동안 삭제 예정으로 두고 그 뒤 금고에서 지웁니다. 그동안 「복구」 · ⌘Z 로 되살립니다") { delete(row.id) }
                .frame(width: Column.slotButton)
        case .restore:
            IconButton(.restore, help: "복구: 삭제 예정을 풀고 목록으로 되돌립니다") { restore(row.id) }
                .frame(width: Column.slotButton)
        }
    }
}
