import AppKit
import NookCore
import NookUI
import SwiftUI

// 관리 윈도우 (#1485). 첫 화면은 잠금 상태와 항목 목록이고, 자주 쓰지 않는 것은 톱니바퀴 안의 설정 화면에 섹션으로 둔다.
// 뒤에 다른 앱의 설정 페이지로 옮겨 갈 것이라, 섹션마다 자기 상태(State)와 동작(Actions)만 받는 독립된 뷰로 둔다.
// 섹션끼리는 서로를 모르고, 윈도우는 섹션을 늘어놓기만 한다.

// MARK: 금고 섹션

/// 관리 윈도우의 첫 화면: 잠금 상태 · 열기 · 잠그기와 항목 목록(등록 · 입력 · 삭제 · 복구 · ⌘Z), 설정으로 가는 톱니바퀴.
/// 단축키와 탭이 같은 화면을 연다 (#1507).
struct VaultSectionState: Equatable {
    var access = StatusPopoverModel.VaultAccess.locked
    /// 열려 있으면 승인 윈도우가 끝나는 시각.
    var unlockedUntil: Date?
    var items: [VaultItem] = []
    var rotationPending: Set<UUID> = []
}

struct VaultSectionActions {
    let unlock: () -> Void
    let lockNow: () -> Void
    let openVaultKey: () -> Void
    let openRegister: () -> Void
    let openItem: (UUID) -> Void
    let type: (UUID) -> Void
    let delete: (UUID) -> Void
    let restore: (UUID) -> Void
}

struct VaultSectionView: View {
    let state: VaultSectionState
    let actions: VaultSectionActions
    let openSettings: () -> Void

    var body: some View {
        GlassCard {
            HStack(spacing: Space.row) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                SectionTitle(SettingsSection.vault.title)
                Text(statusText)
                    .textStyle(.note)
                Spacer()
                accessButton
                    .buttonKind(.secondary)
                IconButton(.settings, help: "금고 설정", action: openSettings)
            }
            if state.access == .unlocked {
                itemList
            }
        }
    }

    @ViewBuilder
    private var itemList: some View {
        HStack {
            SectionTitle("항목 \(state.items.filter { $0.deletedAt == nil }.count)개")
            Spacer()
            IconButton(.add, help: "항목 등록", action: actions.openRegister)
        }
        Text("⌘Z 는 이 목록에서 지운 항목을 최근 것부터 되살립니다")
            .textStyle(.fine)
        if state.items.isEmpty {
            Text("아직 없습니다")
                .textStyle(.note)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                VStack(alignment: .leading, spacing: Space.tight) {
                    ForEach(ItemListRow.rows(state.items, at: Date(), showsInput: true)) { row in
                        ItemListLine(row: row, isRotationPending: state.rotationPending.contains(row.id), open: actions.openItem,
                                     type: actions.type, delete: actions.delete, restore: actions.restore)
                    }
                }
            }
        }
    }

    private var statusColor: Color {
        switch state.access {
        case .unlocked: return Palette.ok
        case .locked: return Palette.muted
        case .missing, .needsRecovery, .unreadable: return Palette.warning
        }
    }

    private var statusText: String {
        switch state.access {
        case .missing: return "없음"
        case .locked: return "잠김"
        case .needsRecovery: return "등록된 지문이 바뀌어 잠김"
        case .unreadable: return "열렸지만 읽지 못함"
        case .unlocked: return state.unlockedUntil.map { "열림 · \(Self.clock.string(from: $0)) 까지" } ?? "열림"
        }
    }

    @ViewBuilder
    private var accessButton: some View {
        switch state.access {
        case .missing: Button("만들기 · 복구", action: actions.openVaultKey)
        case .locked: Button("Touch ID로 열기", action: actions.unlock)
        case .needsRecovery: Button("복구 코드 입력", action: actions.openVaultKey)
        case .unlocked, .unreadable: Button("잠그기", action: actions.lockNow)
        }
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

// MARK: 금고 설정 섹션

/// 금고에 가끔 하는 일: 키체인에서 가져오기(이관) · 복구 코드 확인 · 용도 다시 맞추기.
struct VaultUpkeepActions {
    let openImport: () -> Void
    let checkRecoveryCode: () -> Void
    /// 「용도 다시 맞추기」 (#1507).
    let openPurposeReview: () -> Void
}

struct VaultUpkeepView: View {
    let access: StatusPopoverModel.VaultAccess
    let actions: VaultUpkeepActions

    var body: some View {
        GlassCard {
            SectionTitle(SettingsSection.vault.title)
            HStack(spacing: Space.row) {
                Button("키체인에서 가져오기", action: actions.openImport)
                    .buttonKind(.secondary)
                    .help("키체인 항목 · 이전 버전 항목을 금고로 옮깁니다. 원래 키체인 항목은 지우지 않습니다")
                if access == .locked || access == .unlocked {
                    Button("복구 코드 확인", action: actions.checkRecoveryCode)
                        .buttonKind(.secondary)
                        .help("보관한 코드가 이 금고의 것인지 확인합니다. 금고를 열거나 바꾸지 않습니다")
                }
                if access == .unlocked {
                    Button("용도 다시 맞추기", action: actions.openPurposeReview)
                        .buttonKind(.secondary)
                        .help("용도가 암호 · 일반인 필드를 필드 이름으로 다시 보고, 바꿀 후보를 고르면 Touch ID 를 받아 한 번에 바꿉니다")
                }
                Spacer()
            }
        }
    }
}

// MARK: 용도 다시 맞추기 (#1507)

/// 「용도 다시 맞추기」 시트의 상태: 후보 줄(항목 · 필드 이름 · 지금 용도 → 제안 용도)과 체크. 값은 없다.
final class PurposeReviewModel: ObservableObject {
    struct Line: Identifiable {
        let change: PurposeChange
        let text: String
        var id: String { change.id }
    }

    let lines: [Line]
    /// 체크한 후보. 처음에는 모두 체크한다.
    @Published var checked: Set<String>

    init(changes: [PurposeChange], contents: VaultContents) {
        lines = changes.map { Line(change: $0, text: $0.line(in: contents)) }
        checked = Set(changes.map(\.id))
    }

    var chosenChanges: [PurposeChange] {
        lines.filter { checked.contains($0.id) }.map(\.change)
    }
}

struct PurposeReviewView: View {
    @ObservedObject var model: PurposeReviewModel
    let cancel: () -> Void
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            SectionTitle("용도 다시 맞추기")
            Text("용도가 암호 · 일반인 필드를 필드 이름으로 다시 본 후보입니다. 고른 줄만 Touch ID 를 받은 뒤 한 번에 바꿉니다")
                .textStyle(.fine)
                .fixedSize(horizontal: false, vertical: true)
            if model.lines.isEmpty {
                Text("바꿀 후보가 없습니다")
                    .textStyle(.note)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.tight) {
                        ForEach(model.lines) { line in
                            Toggle(line.text, isOn: Binding(get: { model.checked.contains(line.id) },
                                                            set: { on in
                                                                if on { model.checked.insert(line.id) } else { model.checked.remove(line.id) }
                                                            }))
                                .toggleStyle(.checkbox)
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
            HStack {
                Spacer()
                Button("취소", action: cancel)
                Button("바꾸기", action: apply)
                    .buttonKind(.primary)
                    .disabled(model.chosenChanges.isEmpty)
            }
        }
        .padding(Space.screen)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: 백업 섹션

/// 백업 섹션: 지금 폴더 경로와 「폴더 변경」 · 「폴더 열기」. 백업은 끌 수 없다(docs/design/secrets.md 「흐름」 백업).
struct BackupSectionState: Equatable {
    var folder: String?
    /// 마지막 금고 쓰기의 백업 복사가 실패했다. 저장은 됐다.
    var failed = false
}

struct BackupSectionActions {
    let changeFolder: () -> Void
    let openFolder: () -> Void
}

struct BackupSectionView: View {
    let state: BackupSectionState
    let actions: BackupSectionActions

    var body: some View {
        GlassCard {
            SectionTitle(SettingsSection.backup.title)
            Text(state.folder ?? "금고를 만들거나 열면 기본 폴더로 정해집니다")
                .textStyle(.note)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(state.folder ?? "")
            HStack(spacing: Space.row) {
                Button("폴더 변경", action: actions.changeFolder)
                    .buttonKind(.secondary)
                Button("폴더 열기", action: actions.openFolder)
                    .buttonKind(.secondary)
                    .disabled(state.folder == nil)
                Spacer()
            }
            if state.failed {
                Label("백업 폴더에 복사하지 못함 (금고 저장은 됨)", systemImage: "exclamationmark.triangle")
                    .textStyle(.warning)
            }
            Text("금고가 바뀔 때마다 최신 사본 하나를 바꿔 둡니다. 폴더를 바꾸면 이전 폴더의 사본은 그대로 남습니다")
                .textStyle(.fine)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: 에이전트 섹션

/// 에이전트 섹션: 요청을 받는지 · 알림 권한 상태 · 「알림 설정 열기」 · 최근 실행(앱 메모리, 앱을 끄면 사라짐).
struct AgentSectionActions {
    let openNotificationSettings: () -> Void
    /// 섹션이 보일 때 알림 권한을 다시 읽는다(묻지 않는다).
    let refreshAuthorization: () -> Void
}

struct AgentSectionView: View {
    @ObservedObject var model: AgentStatusModel
    let actions: AgentSectionActions

    var body: some View {
        GlassCard {
            HStack(spacing: Space.row) {
                Circle()
                    .fill(model.listening ? Palette.ok : Palette.muted)
                    .frame(width: 8, height: 8)
                SectionTitle(SettingsSection.agent.title)
                Text(model.listening ? "nook secrets 요청 받음" : "nook secrets 요청 받지 않음")
                    .textStyle(.note)
                Spacer()
            }
            HStack(spacing: Space.row) {
                Text("알림")
                    .textStyle(.caption)
                Text(notificationText)
                    .textStyle(model.notificationsAllowed == false ? .warning : .note)
                Spacer()
                Button("알림 설정 열기", action: actions.openNotificationSettings)
                    .buttonKind(.secondary)
            }
            SectionTitle("최근 실행")
            if model.recentRuns.isEmpty {
                Text("아직 없습니다")
                    .textStyle(.note)
            } else {
                VStack(alignment: .leading, spacing: Space.tight) {
                    ForEach(Array(model.recentRuns.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .textStyle(.codeSmall)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(line)
                    }
                }
            }
            Text("최근 실행은 앱이 켜져 있는 동안만 메모리에 둡니다. 파일로 남기지 않습니다")
                .textStyle(.fine)
        }
        .onAppear(perform: actions.refreshAuthorization)
    }

    private var notificationText: String {
        switch model.notificationsAllowed {
        case true?: return "켜짐 · 실행 · 거부마다 알립니다"
        case false?: return "꺼짐 · 실행 알림 없이 최근 실행에만 보입니다"
        case nil: return "아직 묻지 않음 · 처음 에이전트 요청 때 묻습니다"
        }
    }
}

// MARK: 어댑터 섹션

/// 어댑터 섹션: 등록표(앱에 든 셋은 「앱에 포함」) · 「프로그램 등록」 · 실행 파일이 바뀐 프로그램의 「다시 확인」.
/// 등록표는 금고 안에 있어 금고가 잠겨 있으면 앱에 든 어댑터만 보인다.
struct AdapterSectionState: Equatable {
    var locked = true
    var rows: [AdapterRow] = AdapterRow.rows(AdapterRegistration.builtins) { _ in true }
}

struct AdapterSectionActions {
    let registerProgram: () -> Void
    let reconfirm: (AdapterKind) -> Void
}

struct AdapterSectionView: View {
    let state: AdapterSectionState
    let actions: AdapterSectionActions

    var body: some View {
        GlassCard {
            HStack {
                SectionTitle(SettingsSection.adapter.title)
                Spacer()
                Button("프로그램 등록", action: actions.registerProgram)
                    .buttonKind(.secondary)
                    .disabled(state.locked)
                    .help("실행 파일을 골라 이름과 동작(읽기 · 쓰기)을 붙입니다. Touch ID 를 받아 내용 해시로 고정합니다")
            }
            ForEach(state.rows) { row in
                HStack(spacing: Space.row) {
                    VStack(alignment: .leading, spacing: Space.hairline) {
                        Text(row.name)
                            .textStyle(.emphasis)
                        Text(row.detail)
                            .textStyle(.fine)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(row.detail)
                    }
                    Spacer()
                    if row.needsReconfirmation {
                        Text("실행 파일이 바뀜")
                            .textStyle(.badge)
                        Button("다시 확인") { actions.reconfirm(row.kind) }
                            .buttonKind(.secondary)
                            .help("지금 파일로 다시 고정합니다(Touch ID). 확인 전에는 실행하지 않습니다")
                    }
                }
            }
            if state.locked {
                Text("금고가 잠겨 있어 등록한 프로그램을 보이지 않습니다")
                    .textStyle(.note)
            }
        }
    }
}

/// 「프로그램 등록」 입력: 이름 · 식별자 · 동작 목록(이름 + 읽기 · 쓰기). 값은 없다.
final class ProgramRegistrationModel: ObservableObject {
    struct ActionRow: Equatable {
        var name = ""
        var access = Access.read
    }

    @Published var path = ""
    @Published var displayName = ""
    @Published var kind = ""
    @Published var actions: [ActionRow] = [ActionRow()]

    /// 식별자 자리 표시: 파일 이름을 소문자로, [a-z0-9-] 밖 글자는 「-」로 바꾼다.
    static func suggestedKind(_ fileName: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        return String(fileName.lowercased().map { allowed.contains($0) ? $0 : "-" })
    }

    var registeredActions: [RegisteredAction] {
        actions.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { RegisteredAction(name: $0.name.trimmingCharacters(in: .whitespaces), access: $0.access) }
    }
}

struct ProgramRegistrationView: View {
    @ObservedObject var model: ProgramRegistrationModel
    let cancel: () -> Void
    let register: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            SectionTitle("프로그램 등록")
            Text(model.path)
                .textStyle(.codeSmall)
                .lineLimit(1)
                .truncationMode(.middle)
            LabeledRow("이름") { TextField("배포 도구", text: $model.displayName) }
            LabeledRow("식별자") { TextField("deploy-tool", text: $model.kind).textStyle(.codeSmall) }
            HStack {
                SectionTitle("동작")
                Spacer()
                Button("동작 추가") { model.actions.append(.init()) }
                    .buttonKind(.secondary)
            }
            ForEach(model.actions.indices, id: \.self) { index in
                actionRow(index)
            }
            Text("에이전트가 nook secrets connect 로 부를 동작입니다. 목록 밖 동작은 쓰기로 봅니다. 등록하면 Touch ID 를 받고 지금 파일의 해시로 고정합니다")
                .textStyle(.fine)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("취소", action: cancel)
                Button("등록", action: register)
                    .buttonKind(.primary)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(Space.screen)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func actionRow(_ index: Int) -> some View {
        let name = Binding(get: { model.actions.indices.contains(index) ? model.actions[index].name : "" },
                           set: { if model.actions.indices.contains(index) { model.actions[index].name = $0 } })
        let access = Binding(get: { model.actions.indices.contains(index) ? model.actions[index].access : .write },
                             set: { if model.actions.indices.contains(index) { model.actions[index].access = $0 } })
        return HStack(spacing: Space.row) {
            TextField("동작 이름", text: name)
            Picker("", selection: access) {
                Text("읽기").tag(Access.read)
                Text("쓰기").tag(Access.write)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            IconButton(.delete, help: "동작 삭제") {
                if model.actions.indices.contains(index) { model.actions.remove(at: index) }
            }
        }
    }
}

// MARK: 윈도우

final class SettingsModel: ObservableObject {
    @Published var vault = VaultSectionState()
    @Published var backup = BackupSectionState()
    @Published var adapters = AdapterSectionState()
    /// 톱니바퀴 안의 설정 화면을 보는 중이다. 아니면 항목 목록이다.
    @Published var showsSettings = false
    /// 팝오버의 안내 줄로 열었으면 그 섹션으로 옮긴다.
    @Published var focus: SettingsSection?
}

/// 관리 윈도우. ⌘Z 는 이 윈도우의 목록에서 지운 항목만 되살린다(윈도우마다 NSUndoManager).
final class SettingsWindow: NSWindow {
    private let deletionUndo = UndoManager()
    override var undoManager: UndoManager? { deletionUndo }

    @objc func undo(_ sender: Any?) {
        deletionUndo.undo()
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var agent: AgentStatusModel
    let vaultActions: VaultSectionActions
    let upkeepActions: VaultUpkeepActions
    let backupActions: BackupSectionActions
    let agentActions: AgentSectionActions
    let adapterActions: AdapterSectionActions

    var body: some View {
        Group {
            if model.showsSettings { settings } else { items }
        }
        .frame(width: 500, height: 620)
    }

    private var items: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                VaultSectionView(state: model.vault, actions: vaultActions) { model.showsSettings = true }
                // 백업 카드는 설정 안에 있어, 실패만은 첫 화면에서 알린다.
                if model.backup.failed {
                    Button {
                        model.focus = .backup
                        model.showsSettings = true
                    } label: {
                        Label("백업 폴더에 복사하지 못했습니다 · 금고 설정 › 백업", systemImage: "exclamationmark.triangle")
                            .textStyle(.warning)
                            .textButtonInset()
                    }
                    .buttonStyle(.plain)
                    .textButtonHover()
                }
            }
            .padding(Space.screen)
        }
    }

    private var settings: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.section) {
                    HStack(spacing: Space.row) {
                        IconButton(.back, help: "항목 목록으로") { model.showsSettings = false }
                        SectionTitle("금고 설정")
                    }
                    VaultUpkeepView(access: model.vault.access, actions: upkeepActions)
                        .id(SettingsSection.vault)
                    BackupSectionView(state: model.backup, actions: backupActions)
                        .id(SettingsSection.backup)
                    AgentSectionView(model: agent, actions: agentActions)
                        .id(SettingsSection.agent)
                    AdapterSectionView(state: model.adapters, actions: adapterActions)
                        .id(SettingsSection.adapter)
                }
                .padding(Space.screen)
            }
            .onAppear { scroll(proxy) }
            .onChange(of: model.focus) { _ in scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let focus = model.focus else { return }
        // 맨 위 섹션이면 돌아가는 버튼까지 보이게 그대로 둔다.
        if focus != SettingsSection.allCases.first { withAnimation { proxy.scrollTo(focus, anchor: .top) } }
        DispatchQueue.main.async { model.focus = nil }
    }
}

final class SettingsWindowController: NSWindowController {
    let model = SettingsModel()

    init(agent: AgentStatusModel, vault: VaultSectionActions, upkeep: VaultUpkeepActions, backup: BackupSectionActions, agentActions: AgentSectionActions,
         adapters: AdapterSectionActions) {
        let window = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "금고 관리"
        super.init(window: window)
        window.contentView = NSHostingView(rootView: SettingsView(model: model, agent: agent, vaultActions: vault, upkeepActions: upkeep,
                                                                  backupActions: backup, agentActions: agentActions,
                                                                  adapterActions: adapters))
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    /// focus 가 없으면 항목 목록, 있으면 설정 화면의 그 섹션을 보인다. screen 은 사람이 쓰고 있는 화면이다.
    func present(focus: SettingsSection?, on screen: NSScreen? = NSScreen.main) {
        model.showsSettings = focus != nil
        window?.moveToFocusedScreen(screen)
        // 「입력」이 앱을 내린 뒤에도 다시 띄울 수 있게 먼저 앱 숨김을 푼다 (#1507).
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if let focus { DispatchQueue.main.async { self.model.focus = focus } }
    }

    var isVisible: Bool { window?.isVisible ?? false }
}
