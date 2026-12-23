import AppKit
import Combine
import NookCore
import NookModules
import NookUI
import SwiftUI

// 금고 윈도우 (#1485). 첫 화면은 잠금 상태와 항목 목록이고, 자주 쓰지 않는 것은 톱니바퀴 안의 설정 화면에 섹션으로 둔다.
// 뒤에 다른 앱의 설정 페이지로 옮겨 갈 것이라, 섹션마다 자기 상태(State)와 동작(Actions)만 받는 독립된 뷰로 둔다.
// 섹션끼리는 서로를 모르고, 윈도우는 섹션을 늘어놓기만 한다.

// MARK: 금고 섹션

/// 금고 윈도우의 첫 화면: 잠금 상태 · 열기 · 잠그기와 항목 목록(등록 · 입력 · 삭제 · 복구 · ⌘Z), 설정으로 가는 톱니바퀴.
/// 단축키와 탭이 같은 화면을 연다 (#1507).
struct VaultSectionState: Equatable {
    var access = VaultAccess.locked
    /// 열려 있으면 승인 윈도우가 끝나는 시각.
    var unlockedUntil: Date?
    var items: [VaultItem] = []
    /// 로그인 항목마다 목록에 보일 URL (#1564).
    var urls: [UUID: String] = [:]
    /// 태그 목록. 순서대로다 (ADR-0062).
    var tags: [VaultTag] = []
    /// 금고의 인증 방식 (ADR-0061). 금고가 없거나 머리를 읽지 못하면 nil.
    var policy: UnlockPolicy?
    /// 손쉬운 사용이 꺼져 「입력」이 타이핑하지 못한다. 켤 때만 안내 줄이 보인다 (#1552, 이전에는 팝오버에 있었다).
    var accessibilityOff = false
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
    let openAccessibilitySettings: () -> Void
    /// 목록에서 고친 이름을 저장한다. 저장하지 못한 이유는 앱이 알린다.
    let rename: (UUID, String) -> Void
    let tags: TagActions
}

struct VaultSectionView: View {
    let state: VaultSectionState
    let actions: VaultSectionActions
    @ObservedObject var renaming: NameEditing
    /// 이 태그의 항목만 본다.
    @State private var filter: UUID?
    /// 헤더(상태 줄 · 항목 수 · 안내)를 고정하고 목록만 스크롤하는가 (#1552). 풀면 헤더도 목록과 함께 스크롤된다.
    /// 어느 쪽이든 스크롤은 카드 안에서만 일어나고, 카드 틀(테두리 · 바닥)은 같은 자리에 남는다.
    let pinned: Bool
    let togglePin: () -> Void
    let openSettings: () -> Void

    var body: some View {
        GlassCard {
            if state.access != .unlocked {
                statusRow
            } else if pinned {
                header
                list
                    .frame(maxHeight: .infinity)
            } else {
                ScrollArea {
                    VStack(alignment: .leading, spacing: Space.row) {
                        header
                        list
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    /// 헤더: 상태 줄 · 항목 수 · 안내 · 구분선.
    @ViewBuilder
    private var header: some View {
        statusRow
        HStack {
            SectionTitle("항목 \(state.items.filter { $0.deletionRequestedAt == nil }.count)개")
            Spacer()
            IconButton(.add, help: "항목 등록", action: actions.openRegister)
        }
        if let tag = filtered {
            HStack(spacing: Space.row) {
                TagChip(tag.name, remove: { filter = nil })
                Text("태그의 항목만 보는 중").textStyle(.fine)
            }
        } else {
            Text("⌘Z 는 이 목록에서 지운 항목을 최근 것부터 되살립니다")
                .textStyle(.fine)
        }
        // 헤더와 목록의 경계 (#1552).
        SeparatorLine()
    }

    private var statusRow: some View {
        HStack(spacing: Space.row) {
            // 화면 동작(고정)은 왼쪽 끝, 금고 동작(잠그기 · 설정)은 오른쪽 끝에 두어 둘을 나눈다 (#1552).
            ToggleIcon(isOn: pinned, on: .unpin, off: .pin,
                       help: pinned ? "헤더 고정 풀기: 헤더도 목록과 함께 스크롤합니다" : "헤더 고정: 헤더는 두고 목록만 스크롤합니다",
                       action: togglePin)
            // 상태는 신호등 하나로 보인다: 열림 녹색 · 잠김 회색 · 조치 필요 적색. 「열림」 · 「잠김」 글자를 함께 두지 않는다.
            StatusDot(light, name: accessName)
            SectionTitle(SettingsSection.vault.title)
            if let text = statusText {
                Text(text)
                    .textStyle(.note)
            }
            Spacer()
            accessButton
            IconButton(.settings, help: "금고 설정", action: openSettings)
        }
    }

    /// 목록. 헤더를 고정하면 이것만 스크롤 영역이고, 풀면 헤더와 함께 바깥 스크롤 영역 안에 놓인다.
    @ViewBuilder
    private var list: some View {
        if state.items.isEmpty {
            Text("아직 없습니다")
                .textStyle(.note)
        } else if pinned {
            ScrollArea { rows }
        } else {
            rows
        }
    }

    private var rows: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            VStack(alignment: .leading, spacing: Space.tight) {
                ForEach(groups) { group in
                    // 태그가 하나도 없으면 이전처럼 이름순 목록 하나다. 태그가 있을 때만 묶음 제목을 둔다 (ADR-0062).
                    if !state.tags.isEmpty, filtered == nil {
                        Text(group.tag?.name ?? "태그 없음")
                            .textStyle(.subsectionTitle)
                            .foregroundStyle(Palette.muted)
                            .padding(.top, Space.row)
                            .padding(.horizontal, Space.tight)
                    }
                    ForEach(ItemListRow.rows(group.items, at: Date(), showsInput: true, urls: state.urls, tags: state.tags,
                                             under: filtered?.id ?? group.tag?.id)) { row in
                        ItemListLine(row: row, open: actions.openItem, type: actions.type, delete: actions.delete, restore: actions.restore,
                                     draftName: renaming.id == row.id ? $renaming.text : nil, renaming: renaming, filter: { filter = $0.id })
                    }
                }
            }
        }
    }

    /// 지운 태그로 보고 있었으면 전체 목록으로 돌아간다.
    private var filtered: VaultTag? { state.tags.first { $0.id == filter } }

    private var groups: [TagGroup] {
        guard let tag = filtered else { return TagGroup.make(state.items, tags: state.tags) }
        return TagGroup.make(state.items.filter { $0.tagIDs.contains(tag.id) }, tags: [tag])
    }

    private var light: StatusLight {
        switch state.access {
        case .unlocked: return .on
        case .locked: return .off
        case .missing, .needsRecovery, .unreadable: return .alert
        }
    }

    /// 신호등에 마우스를 올리면 보이는 상태 이름. 색만으로 상태를 알리지 않도록 둔다.
    private var accessName: String {
        switch state.access {
        case .missing: return "없음"
        case .locked: return "잠김"
        case .needsRecovery: return "등록된 지문이 바뀌어 잠김"
        case .unreadable: return "열렸지만 읽지 못함"
        case .unlocked: return "열림"
        }
    }

    /// 「금고」 옆의 안내. 열림 · 잠김은 신호등이 보이므로 적지 않고, 열려 있으면 잠길 시각만 적는다.
    private var statusText: String? {
        switch state.access {
        case .missing, .needsRecovery, .unreadable: return accessName
        case .locked: return nil
        case .unlocked: return state.unlockedUntil.map { "\(Self.clock.string(from: $0))에 잠길 예정" }
        }
    }

    @ViewBuilder
    private var accessButton: some View {
        switch state.access {
        case .missing: Button("만들기 · 복구", action: actions.openVaultKey).buttonKind(.secondary)
        // 잠금 상태는 팝오버와 같은 자물쇠 토글이다: 지금 상태를 보이고 누르면 반대로 간다 (#1552).
        case .locked: IconButton(.locked, help: "잠겨 있음 · 누르면 풀기", action: actions.unlock)
        case .needsRecovery: Button("복구 코드 입력", action: actions.openVaultKey).buttonKind(.secondary)
        case .unlocked, .unreadable: IconButton(.unlocked, help: "열려 있음 · 누르면 잠그기", action: actions.lockNow)
        }
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

// MARK: 금고 설정 섹션

/// 금고에 가끔 하는 일: 키체인에서 가져오기(이관) · 복구 코드 확인 · 용도 다시 맞추기 · 인증 방식.
struct VaultUpkeepActions {
    /// 「Touch ID 만으로 열기」 켜기 · 끄기 (ADR-0061). 바꿀 때 지금 방식으로 한 번 확인받는다.
    let setTouchIDOnly: (Bool) -> Void
    let openImport: () -> Void
    let checkRecoveryCode: () -> Void
    /// 「용도 다시 맞추기」 (#1507).
    let openPurposeReview: () -> Void
}

struct VaultUpkeepView: View {
    let access: VaultAccess
    let policy: UnlockPolicy?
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
            if let policy, access == .locked || access == .unlocked {
                Toggle("Touch ID 만으로 열기", isOn: Binding(get: { policy == .touchIDOnly }, set: actions.setTouchIDOnly))
                    .help("켜면 Mac 암호로 열 수 없고, 등록된 지문이 바뀌면 복구 코드가 필요합니다. 켜고 끌 때 지금 방식으로 한 번 확인합니다")
                Text(policy == .touchIDOnly
                     ? "Touch ID 로만 엽니다. Mac 암호를 아는 사람도 금고를 열 수 없습니다"
                     : "Touch ID 또는 Mac 암호로 엽니다. Mac 암호를 아는 사람은 금고를 열 수 있습니다")
                    .textStyle(.fine)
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
                ScrollArea {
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
                    .buttonKind(.secondary)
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
                StatusDot(model.listening ? .on : .off, name: model.listening ? "받는 중" : "꺼짐")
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
                    .buttonKind(.secondary)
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
    /// 목록에서 이름을 고치는 상태 (#1571).
    let renaming = NameEditing()
    /// 톱니바퀴 안의 설정 화면을 보는 중이다. 아니면 항목 목록이다.
    @Published var showsSettings = false
    /// 팝오버의 안내 줄로 열었으면 그 섹션으로 옮긴다.
    @Published var focus: SettingsSection?
}

/// 금고 윈도우. ⌘Z 는 이 윈도우의 목록에서 지운 항목만 되살린다(윈도우마다 NSUndoManager).
final class SettingsWindow: GlassWindow {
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
    /// 지금 내용의 높이. 잠긴 화면은 윈도우를 여기에 맞춘다.
    let naturalHeight: (CGFloat) -> Void

    /// 금고 머리 고정 (#1552). 켜 두는 것이 기본이고 다시 열어도 남는다.
    @AppStorage("vaultHeaderPinned") private var pinned = true

    var body: some View {
        Group {
            if model.showsSettings { settings } else { items }
        }
        // 잠긴 화면은 윈도우가 아직 작아도 제 높이를 알린다. 눌린 높이를 알리면 카드 아래가 잘린다.
        .fixedSize(horizontal: false, vertical: VaultWindowLayout(showsSettings: model.showsSettings, access: model.vault.access) == .locked)
        // 목록 · 설정은 윈도우를 채우고 그 안에서 스크롤한다. 잠긴 금고는 상태 줄 높이만큼만 띄운다 (#1552). 크기는 VaultWindowLayout 이 정한다.
        .background(GeometryReader { proxy in
            Color.clear.onAppear { naturalHeight(proxy.size.height) }.onChange(of: proxy.size.height) { naturalHeight($0) }
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// 카드 틀은 헤더 고정 여부와 상관없이 같은 자리다. 스크롤은 카드 안에서만 일어난다 (#1552).
    private var items: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            VaultSectionView(state: model.vault, actions: vaultActions, renaming: model.renaming, pinned: pinned, togglePin: { pinned.toggle() }) {
                model.showsSettings = true
            }
            // 사람이 할 일은 카드 아래 경고 줄로 알리고, 누르면 할 곳으로 간다. 이전에 팝오버에 있던 손쉬운 사용 · 에이전트 안내도 여기다 (#1552).
            if model.vault.accessibilityOff {
                warningLine("손쉬운 사용에서 「Nook Secrets」를 켜야 입력됩니다 · 시스템 설정 열기", action: vaultActions.openAccessibilitySettings)
            }
            if let attention = agent.attention {
                warningLine(attention.line) { openSection(attention.section) }
            }
            // 백업 카드는 설정 안에 있어, 실패만은 첫 화면에서 알린다.
            if model.backup.failed {
                warningLine("백업 폴더에 복사하지 못했습니다 · 금고 설정 › 백업") { openSection(.backup) }
            }
        }
        .padding(Space.screen)
        .frame(maxHeight: model.vault.access == .unlocked ? .infinity : nil, alignment: .top)
    }

    private func openSection(_ section: SettingsSection) {
        model.focus = section
        model.showsSettings = true
    }

    private func warningLine(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: "exclamationmark.triangle")
                .textStyle(.warning)
                .textButtonInset()
        }
        .buttonStyle(.plain)
        .textButtonHover()
    }

    private var settings: some View {
        ScrollViewReader { proxy in
            ScrollArea {
                VStack(alignment: .leading, spacing: Space.section) {
                    HStack(spacing: Space.row) {
                        IconButton(.back, help: "항목 목록으로") { model.showsSettings = false }
                        SectionTitle("금고 설정")
                    }
                    VaultUpkeepView(access: model.vault.access, policy: model.vault.policy, actions: upkeepActions)
                        .id(SettingsSection.vault)
                    if model.vault.access == .unlocked {
                        TagSectionView(tags: model.vault.tags, items: model.vault.items.filter { $0.deletionRequestedAt == nil }, actions: vaultActions.tags)
                            .id(SettingsSection.tags)
                    }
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

/// 금고 윈도우의 화면마다 다른 크기 (#1571). 목록의 크기만 기억한다. 설정은 단추와 표가 있어 더 넓어야 하고, 목록으로 돌아오면 목록의 크기로 돌아온다.
enum VaultWindowLayout: Equatable {
    case locked, list, settings

    init(showsSettings: Bool, access: VaultAccess) {
        self = showsSettings ? .settings : access == .unlocked ? .list : .locked
    }

    /// 이보다 줄이면 단추가 잘리거나 이름이 거의 보이지 않는다.
    var minimum: CGSize { CGSize(width: self == .settings ? 460 : 340, height: 320) }

    static let remembered = RememberedSize(key: "vaultWindowSize", standard: CGSize(width: 500, height: 652))
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let model = SettingsModel()
    private var layout = VaultWindowLayout.locked
    private var lockedHeight: CGFloat = 0
    private var layoutWatch: AnyCancellable?

    init(agent: AgentStatusModel, vault: VaultSectionActions, upkeep: VaultUpkeepActions, backup: BackupSectionActions, agentActions: AgentSectionActions,
         adapters: AdapterSectionActions) {
        let window = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "금고"
        super.init(window: window)
        model.renaming.name = { [weak self] id in self?.model.vault.items.first { $0.id == id }?.name }
        model.renaming.save = vault.rename
        // 이름을 고치는 중이면 고치기만 취소하고 윈도우는 둔다.
        window.onEscape = { [weak self] in self?.model.renaming.cancel() ?? false }
        // 빈 곳이나 다른 줄을 누르면 고치던 이름을 버리고 끝낸다. 저장은 Return 만이다.
        window.onClickOutsideField = { [weak self] in self?.model.renaming.cancel() }
        let hosting = window.setGlassContent(SettingsView(model: model, agent: agent, vaultActions: vault, upkeepActions: upkeep,
                                            backupActions: backup, agentActions: agentActions,
                                            adapterActions: adapters,
                                            naturalHeight: { [weak self] height in DispatchQueue.main.async { self?.fitLocked(height) } }))
        hosting.sizingOptions = []
        window.delegate = self
        apply(.locked)
        window.center()
        layoutWatch = Publishers.CombineLatest(model.$showsSettings, model.$vault.map(\.access))
            .map(VaultWindowLayout.init(showsSettings:access:)).removeDuplicates().dropFirst()
            // @Published 는 값이 바뀌기 직전에 알린다. 그 자리에서 크기를 바꾸면 이전 상태로 다시 그려 화면이 한 단계 늦는다.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] layout in self?.apply(layout) }
    }

    private func apply(_ layout: VaultWindowLayout) {
        guard let window else { return }
        self.layout = layout
        let size = allowed(VaultWindowLayout.remembered.value, in: window)
        window.setFrame(WindowFit.resized(window.frame, to: size, minimum: allowed(.zero, in: window), visible: window.screen?.visibleFrame), display: true)
    }

    /// 지금 화면에서 둘 수 있는 크기. 잠긴 화면은 상태 줄뿐이라 높이를 조절하지 않는다.
    private func allowed(_ size: CGSize, in window: NSWindow) -> CGSize {
        let minimum = layout.minimum
        return CGSize(width: max(size.width, minimum.width),
                      height: layout == .locked ? lockedHeight + window.glassChrome.height : max(size.height, minimum.height))
    }

    /// 끌어서 조절할 때의 최소 크기. window.minSize 는 정해도 0 으로 읽혀 쓰지 못했다(SwiftUI 내용을 넣은 이 윈도우에서 실측 2026-12-23, macOS 26.5.1).
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize { allowed(frameSize, in: sender) }

    private func fitLocked(_ height: CGFloat) {
        guard layout == .locked, height > 0, height != lockedHeight else { return }
        lockedHeight = height
        apply(.locked)
    }

    /// 사람이 목록에서 조절한 크기만 기억한다.
    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window, layout == .list else { return }
        VaultWindowLayout.remembered.remember(window.frame.size)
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
