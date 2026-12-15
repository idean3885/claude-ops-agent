import Foundation

// 화면 뒤의 판정 · 상태 계산 (#1485). 화면(Sources/Nook)은 자동 테스트가 없어, 어떤 버튼이 보이는지 · 남은 시간 문구 ·
// ⌘Z 대상 · 편집 화면을 열 때 Touch ID 가 필요한지 같은 판정을 여기 순수 타입으로 두고 결정적 테스트로 고정한다.
// 여기 문구는 화면에 그대로 나온다. 값(필드 값)은 어떤 문구에도 넣지 않는다.

// MARK: 삭제 예정 · 복구 (ADR-0053 「흐름」 삭제 · 복구)

/// 남은 시간 문구. 분 단위로 올림한다(9분 1초 남으면 10분).
public enum RemainingTime {
    public static func minutes(until end: Date, from now: Date) -> Int {
        let seconds = end.timeIntervalSince(now)
        guard seconds > 0 else { return 0 }
        return Int((seconds / 60).rounded(.up))
    }

    /// 0분이면 곧 금고에서 지운다(다음 정리 때).
    public static func text(minutes: Int) -> String {
        minutes > 0 ? "\(minutes)분 남음" : "곧 지움"
    }
}

/// 항목 줄의 삭제 버튼 자리. 삭제를 누르면 같은 자리에 「복구」가 대신 나타나, 습관적인 두 번 클릭이 복구가 된다.
public enum DeleteSlot: Equatable {
    case delete
    case restore(minutesLeft: Int)

    public static func of(_ item: VaultItem, at now: Date) -> DeleteSlot {
        guard let deletedAt = item.deletedAt else { return .delete }
        return .restore(minutesLeft: RemainingTime.minutes(until: deletedAt.addingTimeInterval(VaultContents.deletionGrace), from: now))
    }

    public var buttonTitle: String {
        switch self {
        case .delete: return "삭제"
        case .restore: return "복구"
        }
    }
}

/// 항목 목록(팝오버 · 설정) 한 줄. 값은 없고 이름 · 삭제 자리만 있다. 삭제 예정 줄은 흐리게 남은 시간을 보인다.
public struct ItemListRow: Identifiable, Equatable {
    public let id: UUID
    public let label: String
    public let slot: DeleteSlot

    public var isPendingDeletion: Bool { slot != .delete }

    public var remainingText: String? {
        guard case .restore(let minutes) = slot else { return nil }
        return "삭제 예정 · \(RemainingTime.text(minutes: minutes))"
    }

    /// 목록 줄: 삭제 예정 항목도 그 자리에 남긴다(단축키 목록 · 에이전트 요청은 visibleItems 만 본다).
    public static func rows(_ contents: VaultContents, at now: Date) -> [ItemListRow] {
        rows(contents.sortedItems, at: now)
    }

    /// 화면이 들고 있는 항목(값 없음)으로 다시 계산한다. 남은 시간이 흐르는 동안 금고를 다시 읽지 않는다.
    public static func rows(_ items: [VaultItem], at now: Date) -> [ItemListRow] {
        items.map { ItemListRow(id: $0.id, label: PickerFlow.label($0), slot: DeleteSlot.of($0, at: now)) }
    }
}

/// 목록 하나(팝오버 목록 · 설정의 목록 각각)의 ⌘Z 범위. 그 목록에서 지운 「삭제 예정」 항목만 최근 것부터 하나씩 복구한다.
/// 값 변경 · 회전 · 위임 · 인증 방식 저장은 여기 들어오지 않는다(삭제만 noteDeleted 로 적는다).
public struct DeletionScope: Equatable {
    public private(set) var deletedHere: Set<UUID> = []

    public init() {}

    public mutating func noteDeleted(_ id: UUID) {
        deletedHere.insert(id)
    }

    /// ⌘Z. 되살린 항목을 돌려주고, 이 목록에서 지운 삭제 예정 항목이 없으면 nil 이다.
    @discardableResult
    public mutating func undo(in contents: inout VaultContents, at now: Date) -> VaultItem? {
        guard let restored = contents.restoreMostRecent(among: deletedHere, at: now) else { return nil }
        deletedHere.remove(restored.id)
        return restored
    }
}

/// 10분 지난 삭제 예정 항목 정리 시점. 금고가 잠겨 있으면 정리할 수 없고 앱 시작 때 Touch ID 를 묻지 않으므로,
/// 앱 재시작 뒤 첫 잠금 해제 때 바로 지우고 앱이 켜져 있는 동안은 타이머로 지운다(잠겨 있으면 건너뛴다).
public final class DeletionPurger {
    private let isUnlocked: () -> Bool
    private let purge: () -> Void
    private var purgedSinceLaunch = false

    public init(isUnlocked: @escaping () -> Bool, purge: @escaping () -> Void) {
        self.isUnlocked = isUnlocked
        self.purge = purge
    }

    /// 앱이 금고를 연 직후(Touch ID 확인 뒤). 앱 재시작 뒤 처음이면 정리한다.
    public func vaultUnlocked() {
        guard !purgedSinceLaunch, isUnlocked() else { return }
        purgedSinceLaunch = true
        purge()
    }

    /// 주기 점검. 열려 있을 때만 정리한다. 잠겨 있으면 Touch ID 를 묻지 않고 건너뛴다.
    public func tick() {
        guard isUnlocked() else { return }
        purgedSinceLaunch = true
        purge()
    }
}

extension VaultContents {
    /// 10분이 지나 정리할 항목이 있다. 없으면 금고 파일을 다시 쓰지 않는다.
    public func hasExpiredDeletions(at now: Date) -> Bool {
        items.contains { item in
            guard let deletedAt = item.deletedAt else { return false }
            return now >= deletedAt.addingTimeInterval(Self.deletionGrace)
        }
    }
}

// MARK: 편집 화면 열기

/// 조회 화면의 「수정」. 금고가 잠긴 뒤에는 편집 화면을 열 때마다 Touch ID 를 받는다.
public enum EditorOpening: Equatable {
    /// 금고가 열려 있다. 바로 연다.
    case open
    /// 금고가 잠겨 있다. Touch ID 를 받은 뒤 연다.
    case touchID
    /// 보안 칩 키가 무효다. 복구 코드로 금고를 연 뒤에만 연다.
    case recoveryNeeded

    public static func decide(_ state: VaultLock.State) -> EditorOpening {
        switch state {
        case .unlocked: return .open
        case .locked: return .touchID
        case .needsRecovery: return .recoveryNeeded
        }
    }
}

// MARK: 값 참조 (ADR-0053 「흐름」 값 참조)

/// 저장할 때 「같은 값이 이미 있습니다. 참조로 바꿀까요」. 이번에 넣는 값만 본다(그대로 둔 값은 다시 묻지 않는다).
/// 문구에는 필드 이름과 쓰는 곳 항목 이름만 있고 값은 없다.
public struct ReferencePrompt: Equatable {
    public static let message = "같은 값이 이미 있습니다. 참조로 바꿀까요"

    /// 필드마다 하나. 같은 내용 값이 여럿이면 처음 것이다.
    public let candidates: [ReferenceCandidate]
    public let lines: [String]

    public static func make(_ draft: ItemDraft, in contents: VaultContents) -> ReferencePrompt? {
        let written = Set(draft.values.map(\.id))
        let writtenFields = Set(draft.item.fields.filter { written.contains($0.valueID) }.map(\.name))
        var seen: Set<String> = []
        let candidates = contents.referenceCandidates(for: draft).filter {
            writtenFields.contains($0.fieldName) && seen.insert($0.fieldName).inserted
        }
        guard !candidates.isEmpty else { return nil }
        let lines = candidates.map { candidate in
            "필드 「\(candidate.fieldName)」 · 쓰는 곳: \(Self.names(candidate.usedBy, in: contents))"
        }
        return ReferencePrompt(candidates: candidates, lines: lines)
    }

    static func names(_ ids: [UUID], in contents: VaultContents) -> String {
        ids.compactMap { contents.item(id: $0)?.reference }.joined(separator: ", ")
    }
}

/// 편집 화면의 「기존 값 참조」 선택지. 값 내용은 보이지 않고 그 값을 쓰는 곳 항목 이름으로 고른다.
public struct ValueChoice: Identifiable, Equatable {
    public let id: UUID
    public let label: String
    public let isFile: Bool
    public let isSecret: Bool
    /// 파일 키의 원래 파일 이름(표시용). 텍스트는 nil 이다.
    public let fileName: String?

    /// 금고의 값 중 그 종류(텍스트 · 파일)인 것. 쓰는 곳이 없는 값은 남지 않으므로 늘 쓰는 곳이 있다.
    public static func choices(in contents: VaultContents, file: Bool) -> [ValueChoice] {
        contents.values.filter { $0.isFile == file }.compactMap { value in
            let users = contents.usages(ofValue: value.id)
            guard !users.isEmpty else { return nil }
            let purposes = Set(users.flatMap { $0.fields.filter { $0.valueID == value.id }.map(\.purpose.label) })
            let label = "쓰는 곳: \(users.map(\.reference).joined(separator: ", ")) (\(purposes.sorted().joined(separator: " · ")))"
            return ValueChoice(id: value.id, label: label, isFile: value.isFile, isSecret: value.isSecret, fileName: value.fileName)
        }
        .sorted { $0.label < $1.label }
    }
}

// MARK: 위임 (ADR-0053 「결정과 근거」 어댑터별 위임)

extension VaultItem {
    /// 이 항목에서 뜻이 있는 위임 어댑터: 파일 키가 있으면 SSH, 에이전트 요청 어댑터가 API 통신이면 API 통신,
    /// 사람이 등록한 프로그램을 어댑터로 골랐으면 그 프로그램이다. 뜻이 없는 위임은 저장하지 않는다.
    public var delegationTargets: [AdapterKind] {
        Self.delegationTargets(hasFileKey: hasFileKey, deliveryAdapter: deliveryAdapter)
    }

    static func delegationTargets(hasFileKey: Bool, deliveryAdapter: AdapterKind?) -> [AdapterKind] {
        var targets: [AdapterKind] = []
        if hasFileKey { targets.append(.ssh) }
        if deliveryAdapter == .api { targets.append(.api) }
        if let adapter = deliveryAdapter, !AdapterRegistration.builtins.contains(where: { $0.kind == adapter }) {
            targets.append(adapter)
        }
        return targets
    }
}

/// 위임 상태 한 줄. 「SSH: 읽기 켬 · 쓰기 12분 남음」.
public enum DelegationText {
    public static func line(_ name: String, _ delegation: Delegation, at now: Date) -> String {
        let read = delegation.read ? "읽기 켬" : "읽기 꺼짐"
        let write = delegation.writeMinutesLeft(at: now).map { "쓰기 \($0)분 남음" } ?? "쓰기 꺼짐"
        return "\(name): \(read) · \(write)"
    }
}

/// 어댑터의 화면 이름: 앱에 든 것은 등록표의 이름(SSH · API 통신 · 타이핑), 등록한 프로그램은 그 표시 이름이다.
public enum AdapterName {
    public static func of(_ kind: AdapterKind, registry: [AdapterRegistration] = AdapterRegistration.builtins) -> String {
        registry.first { $0.kind == kind }?.displayName ?? kind.rawValue
    }
}

extension CredentialKind {
    public var label: String {
        switch self {
        case .ssh: return "SSH 자격 증명"
        case .api: return "API 자격 증명"
        case .login: return "로그인"
        case .general: return "일반"
        }
    }
}

// MARK: 조회 화면

/// 항목을 열면 먼저 뜨는 조회 화면. 필드 이름 · 용도 · 값은 가림 · 참조 · 어댑터 · 위임 · 인증 방식 유무 · 터널.
public struct ItemOverview: Equatable {
    public struct FieldLine: Equatable {
        public let name: String
        public let purpose: String
        /// 둘 이상이 쓰는 값이면 「참조: 쓰는 곳 N」.
        public let reference: String?
    }

    public let title: String
    public let kind: String
    public let adapter: String
    public let fields: [FieldLine]
    public let delegations: [String]
    public let authScheme: String
    public let tunnel: String?
    public let deletion: String?

    /// 값은 늘 가린다.
    public static let hiddenValue = "••••••"

    public static func make(_ item: VaultItem, in contents: VaultContents, at now: Date) -> ItemOverview {
        let registry = contents.adapterRegistry
        let fields = item.fields.map { field -> FieldLine in
            let users = contents.usages(ofValue: field.valueID).count
            return FieldLine(name: field.name, purpose: field.purpose.label, reference: users > 1 ? "참조: 쓰는 곳 \(users)" : nil)
        }
        let adapter = item.deliveryAdapter.map { AdapterName.of($0, registry: registry) } ?? "없음 (단축키 입력만)"
        let delegations = item.delegationTargets.map {
            DelegationText.line(AdapterName.of($0, registry: registry), item.delegation(for: $0), at: now)
        }
        let tunnel = item.tunnel.map { tunnel -> String in
            let via = contents.item(id: tunnel.viaItemID)?.reference ?? "(없는 항목)"
            return "\(via) → \(tunnel.remoteHost):\(tunnel.remotePort)"
        }
        let deletion: String?
        if case .restore(let minutes) = DeleteSlot.of(item, at: now) {
            deletion = "삭제 예정 · \(RemainingTime.text(minutes: minutes))"
        } else {
            deletion = nil
        }
        return ItemOverview(title: PickerFlow.label(item), kind: item.credentialKind.label, adapter: adapter, fields: fields,
                            delegations: delegations, authScheme: item.authScheme == nil ? "인증 방식 없음" : "인증 방식 있음",
                            tunnel: tunnel, deletion: deletion)
    }
}

// MARK: 팝오버 · 설정

/// 팝오버의 사용 안내 한 줄. 단축키는 앱이 실제로 등록한 값을 넣는다.
public enum UsageGuide {
    public static func text(hotKey: String) -> String {
        "로그인 입력란에 커서 → \(hotKey) → 항목 선택 → Enter"
    }
}

/// 단축키 표시. 수식 키 순서는 macOS 메뉴와 같다(⌃ ⌥ ⇧ ⌘).
public enum HotKeyLabel {
    public static func text(control: Bool, option: Bool, shift: Bool, command: Bool, key: String) -> String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
    }
}

/// 설정 화면의 섹션. 뒤에 다른 앱의 설정 페이지로 옮겨 갈 수 있게 섹션마다 독립된 화면이다.
public enum SettingsSection: String, CaseIterable, Identifiable {
    case vault
    case backup
    case agent
    case adapter

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .vault: return "금고"
        case .backup: return "백업"
        case .agent: return "에이전트"
        case .adapter: return "어댑터"
        }
    }
}

/// 팝오버의 에이전트 줄에 붙는 조치 안내. 사람이 할 일이 있을 때만 있다.
public enum AgentAttention: Equatable {
    /// 알림 권한이 꺼져 있어 실행 알림이 보이지 않는다.
    case notificationsOff
    /// 등록한 프로그램의 실행 파일이 바뀌어 다시 확인해야 실행된다.
    case adapterNeedsReconfirmation(String)

    public static func evaluate(notificationsAllowed: Bool?, reconfirm: [String]) -> AgentAttention? {
        if let name = reconfirm.first { return .adapterNeedsReconfirmation(name) }
        if notificationsAllowed == false { return .notificationsOff }
        return nil
    }

    public var line: String {
        switch self {
        case .notificationsOff: return "알림이 꺼져 있습니다 · 설정 › 에이전트에서 켜기"
        case .adapterNeedsReconfirmation(let name): return "어댑터 「\(name)」 다시 확인 필요 · 설정 › 어댑터"
        }
    }

    public var section: SettingsSection {
        switch self {
        case .notificationsOff: return .agent
        case .adapterNeedsReconfirmation: return .adapter
        }
    }
}

/// 에이전트 알림 문구. 값은 없다.
public enum AgentNotice {
    /// 거부 사유 코드: 고정한 실행 파일이 바뀐 어댑터(AgentService.Denial.Code.needsReconfirmation).
    public static let reconfirmationCode = AgentService.Denial.Code.needsReconfirmation.rawValue

    /// 최근 실행 줄의 명령 자리 첫 낱말이 어댑터 식별자다(connect: 「ssh exec」). 그 화면 이름.
    public static func adapterName(command: String, registry: [AdapterRegistration] = AdapterRegistration.builtins) -> String {
        let kind = command.split(separator: " ").first.map(String.init) ?? command
        return AdapterName.of(AdapterKind(rawValue: kind), registry: registry)
    }

    /// 사전 조건 실패: 제목은 어댑터 이름 · 항목, 본문은 사유 첫 줄.
    public static func precondition(adapterName: String, item: String, reason: String) -> (title: String, body: String) {
        let firstLine = reason.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return ("\(adapterName) 사전 조건 실패 · \(item)", firstLine.isEmpty ? "사유 없음" : firstLine)
    }

    public static func reconfirmation(adapterName: String, item: String) -> (title: String, body: String) {
        ("어댑터 「\(adapterName)」 다시 확인 필요",
         "\(item) 요청을 실행하지 않았습니다. 실행 파일이 등록 때와 다릅니다. 설정 › 어댑터에서 「다시 확인」(Touch ID)")
    }
}

/// 인증 방식 저장 확인 문구 (ADR-0053 「흐름」 에이전트 요청). 기본 주소와 자리(용도 → 위치 · 이름)만 보이고 값은 없다.
/// Touch ID 확인 대화상자의 이유 문구로 쓴다. 에이전트가 제안한 것과 편집 화면에서 고친 것이 같은 문구다.
public enum AuthSchemePrompt {
    public static func reason(item: String, scheme: AuthScheme) -> String {
        let places = scheme.placements.map { "\($0.purpose.label) → \(locationLabel($0.location)) \($0.name)" }.joined(separator: ", ")
        return "이 인증 방식을 저장할까요: \(item) · \(scheme.baseURL) · \(places)"
    }

    public static func locationLabel(_ location: AuthScheme.Location) -> String {
        switch location {
        case .header: return "헤더"
        case .path: return "경로"
        case .query: return "질의"
        }
    }
}

/// 설정의 어댑터 섹션 한 줄. 앱에 든 어댑터는 「앱에 포함」, 등록한 프로그램은 경로 · 동작이고, 실행 파일이 바뀐 프로그램은 「다시 확인」이 붙는다.
public struct AdapterRow: Identifiable, Equatable {
    public var id: String { kind.rawValue }
    public let kind: AdapterKind
    public let name: String
    public let detail: String
    public let isBuiltin: Bool
    public let needsReconfirmation: Bool

    public static func rows(_ registry: [AdapterRegistration], isCurrent: (AdapterRegistration) -> Bool) -> [AdapterRow] {
        registry.map { registration in
            guard !registration.isBuiltin else {
                return AdapterRow(kind: registration.kind, name: registration.displayName, detail: "앱에 포함", isBuiltin: true,
                                  needsReconfirmation: false)
            }
            var detail = ""
            if case .sha256(let path, _) = registration.pin { detail = path }
            let actions = registration.actions.map { "\($0.name)(\(accessLabel($0.access)))" }.joined(separator: ", ")
            if !actions.isEmpty { detail += " · 동작: \(actions)" }
            return AdapterRow(kind: registration.kind, name: registration.displayName, detail: detail, isBuiltin: false,
                              needsReconfirmation: !isCurrent(registration))
        }
    }

    /// 동작 표시. 표시가 없으면 쓰기로 본다.
    public static func accessLabel(_ access: Access?) -> String {
        switch access {
        case .read?: return "읽기"
        case .write?: return "쓰기"
        case nil: return "표시 없음 · 쓰기로 봄"
        }
    }
}
