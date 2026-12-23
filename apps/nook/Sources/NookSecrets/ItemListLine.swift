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
/// 줄 자체는 누르지 않는다. 「입력」 버튼이 보이면 사람은 줄을 눌러 볼 생각을 하지 않아, 상세로 가는 길이 숨는다.
/// 삭제 버튼 자리는 하나이고, 지우면 같은 자리 · 같은 폭의 「복구」가 된다. 삭제 예정 줄은 흐리게 남은 시간을 보인다.
struct ItemListLine: View {
    let row: ItemListRow
    let isRotationPending: Bool
    let open: (UUID) -> Void
    let type: (UUID) -> Void
    let delete: (UUID) -> Void
    let restore: (UUID) -> Void

    var body: some View {
        HStack(spacing: Space.row) {
            summary
            inputButton
            detailButton
            slotButton
        }
    }

    /// 줄에서 동작 버튼을 뺀 나머지: 이름 · 보류 · 남은 시간, 로그인 항목이면 그 아래 URL (#1564).
    private var summary: some View {
        VStack(alignment: .leading, spacing: Space.hairline) {
            title
            if let url = row.url {
                Text(url)
                    .textStyle(.fine)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(row.isPendingDeletion ? Emphasis.pending : 1)
                    .help(url)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.tight)
        .padding(.vertical, Space.hairline)
    }

    private var title: some View {
        HStack(spacing: Space.row) {
            Text(row.label)
                .textStyle(.emphasis)
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(row.isPendingDeletion ? Emphasis.pending : 1)
            if isRotationPending, !row.isPendingDeletion {
                Text("보류")
                    .textStyle(.badge)
                    .help("이전 회전의 새 값이 남아 있습니다. 편집 화면에서 그 필드의 「넣기」 후 저장")
            }
            if let remaining = row.remainingText {
                Text(remaining)
                    .textStyle(.fine)
                    .fixedSize()
            }
        }
        // 잘리는 긴 이름은 마우스를 올리면 전체가 보인다 (#1457).
        .help(row.label)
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
