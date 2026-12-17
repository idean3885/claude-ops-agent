import AppKit
import NookCore
import NookModules
import NookUI
import SwiftUI

/// 상단 바 팝오버가 보여 주는 상태. 값(필드 값)은 담지 않고 항목(필드는 값 id 만 가리킨다)과 권한 상태만 담는다.
final class StatusPopoverModel: ObservableObject {
    /// 금고에 닿을 수 있는가. 팝오버를 여는 것만으로 Touch ID 를 묻지 않는다.
    enum VaultAccess: Equatable {
        case missing
        case locked
        /// 등록된 지문이 바뀌어 보안 칩 키가 무효다. 복구 코드로만 연다.
        case needsRecovery
        case unlocked
        /// 열렸지만 목록을 읽지 못했다.
        case unreadable
    }

    @Published var access = VaultAccess.locked
    /// 목록 항목(삭제 예정 포함, 환경 → 이름 순). 남은 시간은 화면이 시각마다 다시 계산한다.
    @Published var items: [VaultItem] = []
    /// 이전 버전의 회전이 남긴 보류 값이 있는 항목. 값은 담지 않는다 (#1422). 편집 화면에서 넣는다 (#1472).
    @Published var pending: Set<UUID> = []
    @Published var accessibilityTrusted = false
    /// 탭 줄에 보일 설치된 모듈.
    @Published var installed: [Module] = []
}

/// 팝오버의 버튼이 부르는 동작. 실제 처리는 AppDelegate 가 맡는다.
struct StatusPopoverActions {
    let openSettings: (SettingsSection?) -> Void
    let openRegister: () -> Void
    /// Touch ID 로 금고를 연다(승인 윈도우 15분).
    let unlock: () -> Void
    /// 처음 설정 · 백업 복원 · 복구 코드 입력 창.
    let openVaultKey: () -> Void
    /// 항목을 열면 조회 화면이 먼저 뜬다.
    let openItem: (UUID) -> Void
    /// 삭제 버튼 자리: 삭제 · 복구.
    let delete: (UUID) -> Void
    let restore: (UUID) -> Void
    let openAccessibilitySettings: () -> Void
    /// 맨 위 탭을 눌렀다. 다른 탭이면 이 팝오버를 닫고 셸에 알린다.
    let selectTab: (PanelTab) -> Void
}

/// 팝오버 첫 화면 (#1485): 모듈 탭 → 목적 한 줄 → 사용 안내 → 항목 목록. 종료 · 업데이트 · 모듈 설치와 제거는 셸의 홈에 있다 (#1488).
/// 에이전트는 상태 점과 마지막 실행 한 줄, 조치가 필요할 때만 설정으로 가는 안내 줄을 붙인다.
struct StatusPopoverView: View {
    @ObservedObject var model: StatusPopoverModel
    @ObservedObject var agent: AgentStatusModel
    let hotKey: String
    let actions: StatusPopoverActions

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            PanelTabs(installed: model.installed, selected: .module(.secrets), select: actions.selectTab)
            header
            usageGuide
            GlassCard {
                itemsBody
            }
            agentLine
            if !model.accessibilityTrusted {
                accessibilityLine
            }
            footer
        }
        .padding(Space.screen)
        // 320 이면 사이트 이름만 가운데 다른 긴 호스트가 가운데 생략으로 같아 보였다. 40자 안팎이 한 줄에 들어가는 폭이다 (#1457).
        .frame(width: 420)
    }

    private var header: some View {
        HStack(spacing: Space.section) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text("Secrets")
                    .textStyle(.appTitle)
                Text("금고의 자격 증명을 대상의 입력란에 넣습니다")
                    .textStyle(.note)
            }
            Spacer()
        }
        .padding(.horizontal, Space.hairline)
    }

    /// 사용 안내 한 줄. 자세한 키는 마우스를 올리면 보인다.
    private var usageGuide: some View {
        HStack(spacing: Space.row) {
            Image(systemName: "keyboard")
                .textStyle(.note)
            Text(UsageGuide.text(hotKey: hotKey))
                .textStyle(.note)
                .lineLimit(1)
        }
        .padding(.horizontal, Space.hairline)
        .help(UsageGuide.help(hotKey: hotKey))
    }

    @ViewBuilder
    private var itemsBody: some View {
        switch model.access {
        case .missing:
            accessRow("금고가 없습니다", button: "만들기 · 복구", action: actions.openVaultKey)
        case .locked:
            accessRow("금고가 잠겨 있습니다", button: "Touch ID로 열기", action: actions.unlock)
        case .needsRecovery:
            accessRow("등록된 지문이 바뀌어 금고가 잠겼습니다", button: "복구 코드 입력", action: actions.openVaultKey)
        case .unreadable:
            Text("목록을 읽지 못했습니다")
                .textStyle(.note)
        case .unlocked:
            itemList
        }
    }

    private func accessRow(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(text)
                .textStyle(.note)
            Spacer()
            Button(button, action: action)
                .buttonKind(.secondary)
        }
    }

    @ViewBuilder
    private var itemList: some View {
        HStack {
            SectionTitle("항목 \(model.items.filter { $0.deletedAt == nil }.count)개")
            Spacer()
            IconButton("plus", help: "항목 등록", action: actions.openRegister)
        }
        if model.items.isEmpty {
            Text("아직 없습니다")
                .textStyle(.note)
        } else {
            // 남은 시간(분)이 흐르도록 다시 그린다. 계산은 지금 시각으로 한다.
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                let rows = ItemListRow.rows(model.items, at: Date())
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.tight) {
                        ForEach(rows) { row in
                            ItemListLine(row: row, isRotationPending: model.pending.contains(row.id), open: actions.openItem,
                                         type: nil, delete: actions.delete, restore: actions.restore)
                        }
                    }
                }
                .frame(maxHeight: 200)
                .fixedSize(horizontal: false, vertical: rows.count <= 7)
            }
        }
    }

    /// 에이전트: 상태 점과 마지막 실행 한 줄. 조치가 필요할 때만 설정의 해당 섹션으로 가는 줄.
    @ViewBuilder
    private var agentLine: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            HStack(spacing: Space.row) {
                Circle()
                    .fill(agent.listening ? Palette.ok : Palette.muted)
                    .frame(width: 8, height: 8)
                Text(agentText)
                    .textStyle(.note)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(agentText)
            }
            if let attention = agent.attention {
                Button { actions.openSettings(attention.section) } label: {
                    Label(attention.line, systemImage: "exclamationmark.triangle")
                        .textStyle(.warning)
                        .textButtonInset()
                }
                .buttonStyle(.plain)
                .textButtonHover()
            }
        }
        .padding(.horizontal, Space.hairline)
    }

    private var agentText: String {
        if let last = agent.lastRun { return "에이전트 · 마지막 실행 \(last)" }
        return agent.listening ? "에이전트 요청 받음 · 아직 실행 없음" : "에이전트 요청 받지 않음"
    }

    /// 손쉬운 사용이 꺼져 있으면 단축키 입력이 되지 않는다. 켤 때만 보인다.
    private var accessibilityLine: some View {
        HStack(spacing: Space.row) {
            Label("손쉬운 사용에서 「Nook Secrets」를 켜야 입력됩니다", systemImage: "exclamationmark.triangle")
                .textStyle(.warning)
            Spacer()
            Button("시스템 설정 열기", action: actions.openAccessibilitySettings)
                .buttonKind(.secondary)
        }
        .padding(.horizontal, Space.hairline)
    }

    /// 이 모듈에만 해당하는 설정이다. Nook 자체의 설정과 섞이지 않게 이름으로 갈라 둔다.
    private var footer: some View {
        VStack(alignment: .trailing, spacing: Space.group) {
            HStack {
                Button("항목 등록", action: actions.openRegister)
                Spacer()
                Button("금고 설정") { actions.openSettings(nil) }
                    .help("금고 · 백업 · 에이전트 · 어댑터")
            }
        }
        .padding(.horizontal, Space.hairline)
    }
}

/// 항목 목록 한 줄 (팝오버 · 설정의 금고 섹션이 같이 쓴다, #1485). 줄을 누르면 조회 화면이 열린다.
/// 삭제 버튼 자리는 하나이고, 지우면 같은 자리 · 같은 폭의 「복구」가 된다. 삭제 예정 줄은 흐리게 남은 시간을 보인다.
/// 「입력」은 관리 윈도우(설정의 금고 섹션)에만 있다. 팝오버는 type 을 넘기지 않는다 (#1507).
struct ItemListLine: View {
    let row: ItemListRow
    let isRotationPending: Bool
    let open: (UUID) -> Void
    let type: ((UUID) -> Void)?
    let delete: (UUID) -> Void
    let restore: (UUID) -> Void

    var body: some View {
        HStack(spacing: Space.row) {
            if row.isPendingDeletion {
                summary
            } else {
                Button { open(row.id) } label: { summary }
                    .buttonStyle(.plain)
                    .hoverHighlight()
            }
            inputButton
            slotButton
        }
    }

    /// 줄에서 동작 버튼을 뺀 나머지 전체. 빈자리를 눌러도 조회 화면이 열리고, 호버 배경이 보이는 곳이 곧 누를 수 있는 곳이다.
    private var summary: some View {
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.tight)
        .padding(.vertical, Space.hairline)
        .contentShape(Rectangle())
        // 잘리는 긴 이름은 마우스를 올리면 전체가 보인다 (#1457).
        .help(row.isPendingDeletion ? row.label : "\(row.label) · 열기")
    }

    @ViewBuilder
    private var inputButton: some View {
        if let type, row.input != .hidden {
            Button("입력") { type(row.id) }
                .buttonKind(.secondary)
                .disabled(row.input != .enabled)
                .help(row.input.help(hotKey: Module.secrets.hotKey.label))
        }
    }

    /// 삭제 · 복구가 같은 자리에 번갈아 선다. 흐리게 하는 것은 이름뿐이라 「복구」는 또렷하다.
    @ViewBuilder
    private var slotButton: some View {
        switch row.slot {
        case .delete:
            Button(row.slot.buttonTitle) { delete(row.id) }
                .buttonKind(.secondary)
                .frame(width: Column.slotButton)
                .help("삭제: 10분 동안 삭제 예정으로 두고 그 뒤 금고에서 지웁니다. 그동안 「복구」 · ⌘Z 로 되살립니다")
        case .restore:
            Button(row.slot.buttonTitle) { restore(row.id) }
                .buttonKind(.secondary)
                .frame(width: Column.slotButton)
                .help("복구: 삭제 예정을 풀고 목록으로 되돌립니다")
        }
    }
}
