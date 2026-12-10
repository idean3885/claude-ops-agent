import AppKit
import NookCore
import SwiftUI

/// 팝오버 한 줄의 항목 요약. 값은 담지 않고 환경 · 이름만 담는다.
struct ItemSummary: Identifiable, Equatable {
    let id: UUID
    let label: String

    init(_ item: VaultItem) {
        id = item.id
        label = PickerFlow.label(item)
    }
}

/// 상단 바 팝오버가 보여 주는 상태. 값(필드 값)은 담지 않고 항목 요약과 권한 상태만 담는다.
final class StatusPopoverModel: ObservableObject {
    enum ItemList {
        case loaded([ItemSummary])
        /// 금고가 잠겨 있다. 팝오버를 여는 것만으로 지문을 묻지 않는다.
        case locked
        case unreadable
    }

    enum VaultStatus: Equatable {
        case missing
        case locked
        /// 지문 목록이 바뀌어 보안 칩 키가 무효다. 복구 코드로만 연다.
        case needsRecovery
        case unlocked(until: Date)
    }

    @Published var vault = VaultStatus.locked
    /// 백업 폴더 경로. nil 이면 백업 꺼짐이다.
    @Published var backupFolder: String?
    /// 마지막 금고 쓰기의 백업 복사가 실패했다. 저장은 됐다.
    @Published var backupFailed = false

    @Published var items: ItemList = .loaded([])
    /// 이전 버전의 회전이 남긴 보류 값이 있는 항목. 값은 담지 않는다 (#1422). 수정 화면에서 넣는다 (#1472).
    @Published var pending: Set<UUID> = []
    @Published var accessibilityTrusted = false
    /// 플러그인 설치본이 더 높을 때만 있다. 있으면 버전 줄이 업데이트 버튼이 된다.
    @Published var update: AppUpdate?
    /// 업데이트 버튼을 누른 뒤의 결과(대조 중 · 시작함 · 하지 않음과 사유). 있으면 버전 줄 자리에 보인다.
    @Published var updateNotice: String?

    /// 에이전트 요청(nook)을 받는가. 애드혹 서명 · launchd 밖 실행이면 받지 않는다 (#1468).
    @Published var agentListening = false
    /// 알림 권한. nil 이면 아직 묻지 않았다(처음 에이전트 요청 때 묻는다).
    @Published var agentNotificationsAllowed: Bool?
    /// 마지막 에이전트 실행 · 거부 한 줄(시각 · 항목 · 명령 · 결과). 값은 없다.
    @Published var lastAgentActivity: String?
}

/// 팝오버의 버튼이 부르는 동작. 실제 처리는 AppDelegate 가 맡는다.
struct StatusPopoverActions {
    let openRegister: () -> Void
    /// 키체인에서 가져오기 창 (#1469).
    let openImport: () -> Void
    /// 지문으로 금고를 연다(승인 윈도우 15분).
    let unlock: () -> Void
    /// 메모리의 마스터 키를 지금 지운다.
    let lockNow: () -> Void
    /// 처음 설정 · 백업 복원 · 복구 코드 입력 창.
    let openVaultKey: () -> Void
    let chooseBackupFolder: () -> Void
    let delete: (ItemSummary) -> Void
    /// 수정 화면. 회전(키마다 새 값 생성)도 여기서 한다 (#1472).
    let replace: (ItemSummary) -> Void
    let openAccessibilitySettings: () -> Void
    let update: () -> Void
    let quit: () -> Void
}

struct StatusPopoverView: View {
    @ObservedObject var model: StatusPopoverModel
    let actions: StatusPopoverActions

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            header
            vaultCard
            hotKeyCard
            itemsCard
            agentCard
            accessibilityCard
            footer
        }
        .padding(Space.screen)
        // 320 이면 사이트 이름만 가운데 다른 긴 호스트가 가운데 생략으로 같아 보였다. 40자 안팎이 한 줄에 들어가는 폭이다 (#1457).
        .frame(width: 420)
    }

    private var header: some View {
        HStack(spacing: Space.section) {
            ZStack {
                RoundedRectangle(cornerRadius: Radius.appIcon, style: .continuous)
                    .fill(LinearGradient(colors: [Palette.accent, Palette.accentFaded],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "key.fill")
                    .textStyle(.appIcon)
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text("Nook")
                    .textStyle(.appTitle)
                Text("금고의 항목을 단축키로 입력")
                    .textStyle(.note)
            }
        }
        .padding(.horizontal, Space.hairline)
    }

    private var hotKeyCard: some View {
        GlassCard {
            HStack {
                SectionTitle("입력")
                Spacer()
                Text("⌃⌥⌘L")
                    .textStyle(.keyCap)
                    .padding(.horizontal, Space.group)
                    .padding(.vertical, Space.hairline)
                    .background(RoundedRectangle(cornerRadius: Radius.keyCap, style: .continuous).fill(.quaternary))
            }
            Text("Enter 입력 순서대로 · Tab 칸 하나 입력 · 복사")
                .textStyle(.note)
        }
    }

    private var itemsCard: some View {
        GlassCard {
            SectionTitle(itemsTitle)
            itemsBody
        }
    }

    private var itemsTitle: String {
        switch model.items {
        case .loaded(let items): return "등록된 항목 \(items.count)개"
        case .locked, .unreadable: return "등록된 항목"
        }
    }

    @ViewBuilder
    private var itemsBody: some View {
        switch model.items {
        case .locked:
            Text("금고가 잠겨 있습니다")
                .textStyle(.note)
        case .unreadable:
            Text("목록을 읽지 못했습니다")
                .textStyle(.note)
        case .loaded(let items) where items.isEmpty:
            Text("아직 없습니다")
                .textStyle(.note)
        case .loaded(let items):
            ScrollView {
                VStack(alignment: .leading, spacing: Space.tight) {
                    ForEach(items) { item in
                        ItemRow(item: item, isPending: model.pending.contains(item.id), actions: actions)
                    }
                }
            }
            .frame(maxHeight: 160)
            .fixedSize(horizontal: false, vertical: items.count <= 6)
        }
    }

    /// 금고 잠금 상태와 백업 폴더.
    private var vaultCard: some View {
        GlassCard {
            HStack {
                Circle()
                    .fill(vaultColor)
                    .frame(width: 8, height: 8)
                SectionTitle("금고")
                Text(vaultText)
                    .textStyle(.note)
                Spacer()
                vaultButton
                    .buttonKind(.secondary)
            }
            HStack {
                Text("백업")
                    .textStyle(.caption)
                Text(model.backupFolder ?? "꺼짐")
                    .textStyle(.note)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.backupFolder ?? "금고를 만들거나 열면 기본 폴더로 켜집니다")
                Spacer()
                Button("폴더…", action: actions.chooseBackupFolder)
                    .buttonKind(.secondary)
            }
            if model.backupFailed {
                Label("백업 폴더에 복사하지 못함 (금고 저장은 됨)", systemImage: "exclamationmark.triangle")
                    .textStyle(.warning)
            }
        }
    }

    private var vaultColor: Color {
        switch model.vault {
        case .unlocked: return Palette.ok
        case .locked: return Palette.muted
        case .missing, .needsRecovery: return Palette.warning
        }
    }

    private var vaultText: String {
        switch model.vault {
        case .missing: return "없음"
        case .locked: return "잠김"
        case .needsRecovery: return "지문 목록이 바뀌어 잠김"
        case .unlocked(let until): return "열림 · \(Self.clock.string(from: until)) 까지"
        }
    }

    @ViewBuilder
    private var vaultButton: some View {
        switch model.vault {
        case .missing: Button("만들기 · 복구…", action: actions.openVaultKey)
        case .locked: Button("지문으로 열기", action: actions.unlock)
        case .needsRecovery: Button("복구 코드 입력…", action: actions.openVaultKey)
        case .unlocked: Button("잠그기", action: actions.lockNow)
        }
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    /// 에이전트 경로(nook run) 상태: 요청을 받는지, 알림 권한, 마지막 실행 · 거부.
    private var agentCard: some View {
        GlassCard {
            HStack {
                Circle()
                    .fill(model.agentListening ? Palette.ok : Palette.muted)
                    .frame(width: 8, height: 8)
                SectionTitle("에이전트")
                Text(model.agentListening ? "nook 요청 받음" : "nook 요청 받지 않음")
                    .textStyle(.note)
                Spacer()
            }
            if model.agentNotificationsAllowed == false {
                Label("알림이 꺼져 있어 실행 알림 없이 사용 기록에만 남김", systemImage: "bell.slash")
                    .textStyle(.warning)
            }
            if let activity = model.lastAgentActivity {
                Text(activity)
                    .textStyle(.note)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(activity)
            }
        }
    }

    private var accessibilityCard: some View {
        GlassCard {
            HStack {
                Circle()
                    .fill(model.accessibilityTrusted ? Palette.ok : Palette.warning)
                    .frame(width: 8, height: 8)
                SectionTitle("손쉬운 사용")
                Text(model.accessibilityTrusted ? "켜짐" : "꺼짐")
                    .textStyle(.note)
                Spacer()
                if !model.accessibilityTrusted {
                    Button("설정 열기", action: actions.openAccessibilitySettings)
                        .buttonKind(.secondary)
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: Space.group) {
            HStack {
                Button("항목 등록…", action: actions.openRegister)
                Button("키체인에서 가져오기…", action: actions.openImport)
                Spacer()
                Button("종료", action: actions.quit)
                    .keyboardShortcut("q", modifiers: .command)
            }
            versionLine
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, Space.hairline)
    }

    /// 버전 줄 자리. 업데이트 결과가 있으면 그 문구, 없으면 「버전 X」. 설치본이 더 높으면 「X → Y 업데이트」 버튼을 함께 둔다.
    private var versionLine: some View {
        VStack(alignment: .trailing, spacing: Space.tight) {
            Text(model.updateNotice ?? "버전 \(AppUpdater.installedVersion ?? "-")")
                .textStyle(.fine)
            if let update = model.update {
                Button("\(update.installed.description) → \(update.available.description) 업데이트", action: actions.update)
                    .buttonKind(.secondary)
            }
        }
    }
}

/// 항목 한 줄. 수정 · 삭제 두 버튼이다 (#1472). 회전은 키가 여럿이라 키마다 해야 해서 수정 화면의 「생성」으로 일원화했다.
/// 이전 버전의 회전이 남긴 보류가 있으면 「보류」 표시를 달고, 수정 화면에서 넣는다.
private struct ItemRow: View {
    let item: ItemSummary
    let isPending: Bool
    let actions: StatusPopoverActions

    var body: some View {
        HStack(spacing: Space.row) {
            Text(item.label)
                .textStyle(.emphasis)
                .lineLimit(1)
                .truncationMode(.middle)
                // 그래도 잘리는 긴 이름은 마우스를 올리면 전체가 보인다 (#1457).
                .help(item.label)
            if isPending {
                Text("보류")
                    .textStyle(.badge)
                    .help("이전 회전의 새 값이 남아 있다. 수정 화면에서 그 키의 「넣기」 후 저장")
            }
            Spacer()
            IconButton("square.and.pencil", help: "수정: 키 값 · 새 값 생성(회전) · 메모") { actions.replace(item) }
            IconButton("trash", help: "삭제") { actions.delete(item) }
        }
    }
}
