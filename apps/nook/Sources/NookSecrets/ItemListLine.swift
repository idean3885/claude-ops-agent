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
/// 삭제는 복구할 수 없어 빨간 아이콘이고, 누르면 체크 박스가 있는 확인이 뜬다 (#1576).
struct ItemListLine: View {
    let row: ItemListRow
    let open: (UUID) -> Void
    let type: (UUID) -> Void
    let delete: (UUID) -> Void
    /// 고치는 중인 이름. 이 줄이 아니면 nil 이다.
    let draftName: Binding<String>?
    let renaming: NameEditing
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
        if row.input != .hidden {
            IconButton(.input, help: InputButton.help) { type(row.id) }
        }
        // 조회 화면(필드별 복사 · 「수정」)을 연다.
        IconButton(.detail, help: "상세 · 수정") { open(row.id) }
        IconButton(.delete, help: "삭제: 확인하면 바로 지우고 복구할 수 없습니다", danger: true) { delete(row.id) }
    }

    private func nameField(_ name: Binding<String>) -> some View {
        TextField("이름", text: name)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { focused = true }
            .onSubmit(renaming.commit)
            .onChange(of: focused) { if !$0 { renaming.cancel() } }
    }

    /// 줄에서 동작 버튼을 뺀 나머지: 이름, 로그인 항목이면 그 아래 URL (#1564).
    private var summary: some View {
        VStack(alignment: .leading, spacing: Space.hairline) {
            Text(row.label)
                .textStyle(.emphasis)
                .lineLimit(1)
                .truncationMode(.middle)
                .truncationTip(row.label, style: .emphasis)
                .onTapGesture(count: 2) { renaming.begin(row.id) }
                .accessibilityAction(named: "이름 바꾸기") { renaming.begin(row.id) }
            if let url = row.url {
                Text(url)
                    .textStyle(.fine)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .truncationTip(url, style: .fine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.tight)
        .padding(.vertical, Space.hairline)
    }
}
