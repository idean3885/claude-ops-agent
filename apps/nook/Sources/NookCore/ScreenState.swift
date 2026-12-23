import Foundation

// 화면 뒤의 판정 · 상태 계산 (#1485). 화면(Sources/Nook)은 자동 테스트가 없어, 어떤 버튼이 보이는지 · 남은 시간 문구 ·
// ⌘Z 대상 · 편집 화면을 열 때 Touch ID 가 필요한지 같은 판정을 여기 순수 타입으로 두고 결정적 테스트로 고정한다.
// 여기 문구는 화면에 그대로 나온다. 값(필드 값)은 어떤 문구에도 넣지 않는다.

// MARK: 삭제 예정 · 복구 (docs/design/secrets.md 「흐름」 삭제 · 복구)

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
        guard let deletionRequestedAt = item.deletionRequestedAt else { return .delete }
        return .restore(minutesLeft: RemainingTime.minutes(until: deletionRequestedAt.addingTimeInterval(VaultContents.deletionGrace), from: now))
    }

    public var buttonTitle: String {
        switch self {
        case .delete: return "삭제"
        case .restore: return "복구"
        }
    }
}

/// 항목 목록(팝오버 · 설정) 한 줄. 값은 없고 이름 · 입력 버튼 자리 · 삭제 자리만 있다. 삭제 예정 줄은 흐리게 남은 시간을 보인다.
public struct ItemListRow: Identifiable, Equatable {
    public let id: UUID
    public let label: String
    public let slot: DeleteSlot
    /// 금고 윈도우에서만 정해진다. 팝오버 목록은 늘 hidden 이다 (#1507).
    public let input: InputButton
    /// 로그인 항목의 URL (#1564). 상세를 열지 않고 어디에 쓰는 계정인지 보인다. 금고 윈도우에서만 정해진다.
    public let url: String?
    /// 이름 앞에 보일 태그: 묶음 제목으로 이미 보이는 것을 뺀 나머지 (#1571).
    public let tags: [VaultTag]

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
    /// showsInput 은 금고 윈도우만 켠다. 끄면 입력 버튼을 두지 않는 목록(팝오버)이다.
    /// urls 는 항목마다 보일 URL 이다(VaultContents.loginURLs).
    public static func rows(_ items: [VaultItem], at now: Date, showsInput: Bool = false, urls: [UUID: String] = [:],
                            tags: [VaultTag] = [], under heading: UUID? = nil) -> [ItemListRow] {
        items.map { item in
            ItemListRow(id: item.id, label: ItemLabel.text(item), slot: DeleteSlot.of(item, at: now),
                        input: showsInput ? InputButton.of(item) : .hidden, url: urls[item.id],
                        tags: tags.filter { $0.id != heading && item.tagIDs.contains($0.id) })
        }
    }
}

extension VaultContents {
    /// 로그인 항목마다 목록에 보일 URL: 첫 주소 필드의 값 (#1564). 가리지 않는 용도(주소)만 꺼낸다.
    public var loginURLs: [UUID: String] {
        var urls: [UUID: String] = [:]
        for item in items where item.credentialKind == .login {
            guard let field = item.fields.first(where: { $0.purpose == .address }), let stored = value(id: field.valueID), !stored.isFile else { continue }
            let url = stored.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !url.isEmpty { urls[item.id] = url }
        }
        return urls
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
/// 금고를 열 때마다 바로 지우고 열려 있는 동안은 타이머로 지운다(잠겨 있으면 건너뛴다).
/// 첫 해제 때만 지우면, 잠긴 사이 10분이 지난 항목이 다음에 열었을 때 목록에 다시 보인다 (#1488).
public final class DeletionPurger {
    private let isUnlocked: () -> Bool
    private let purge: () -> Void

    public init(isUnlocked: @escaping () -> Bool, purge: @escaping () -> Void) {
        self.isUnlocked = isUnlocked
        self.purge = purge
    }

    /// 금고가 열린 직후(VaultLock.onUnlock)와 주기 점검에서 부른다. 잠겨 있으면 Touch ID 를 묻지 않고 건너뛴다.
    public func tick() {
        guard isUnlocked() else { return }
        purge()
    }
}

extension VaultContents {
    /// 10분이 지나 정리할 항목이 있다. 없으면 금고 파일을 다시 쓰지 않는다.
    public func hasExpiredDeletions(at now: Date) -> Bool {
        items.contains { item in
            guard let deletionRequestedAt = item.deletionRequestedAt else { return false }
            return now >= deletionRequestedAt.addingTimeInterval(Self.deletionGrace)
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

// MARK: 값 참조 (docs/design/secrets.md 「흐름」 값 참조)

/// 값을 가리키는 경로 (#1507). 값은 「항목 › 필드」로만 가리킨다. 값 이름은 같은 항목 · 같은 용도에서 겹쳐 구분되지 않는다.
public enum ValuePath {
    /// 「dev/A › 암호」.
    public static func of(_ item: VaultItem, field: String) -> String {
        text(reference: item.reference, field: field)
    }

    static func text(reference: String, field: String) -> String {
        "\(reference) › \(field)"
    }

    /// 그 항목에서 그 값을 가리키는 첫 필드의 경로.
    static func first(ofValue valueID: UUID, in item: VaultItem) -> String? {
        item.fields.first { $0.valueID == valueID }.map { of(item, field: $0.name) }
    }

    /// 그 값을 가리키는 모든 필드의 경로(항목 목록 순서 → 필드 순서). 삭제 예정 항목도 쓰는 곳이다.
    public static func all(ofValue valueID: UUID, in contents: VaultContents) -> [String] {
        contents.usages(ofValue: valueID).flatMap { item in
            item.fields.filter { $0.valueID == valueID }.map { of(item, field: $0.name) }
        }
    }

    /// 그 필드 말고 같은 값을 가리키는 곳. 그 값을 바꾸면 함께 바뀌는 곳이다.
    public static func others(ofValue valueID: UUID, in contents: VaultContents, excluding itemID: UUID, field: String) -> [String] {
        let own = contents.item(id: itemID).map { of($0, field: field) }
        return all(ofValue: valueID, in: contents).filter { $0 != own }
    }

    /// 여러 곳이면 「첫 경로 외 N」.
    public static func summary(_ paths: [String]) -> String {
        guard let first = paths.first else { return "" }
        return paths.count > 1 ? "\(first) 외 \(paths.count - 1)" : first
    }
}

/// 이미 있는 값을 알리는 토스트 문구 (#1512). 흐름을 막지 않고 알리기만 한다. 「항목 › 필드」만 있고 값 내용은 없다.
public enum ExistingValueNotice {
    /// 참조 추가에서 이 항목이 이미 가리키거나 이미 담은 값을 체크했다.
    public static func duplicate(_ path: String) -> String {
        "이미 있는 값입니다: \(path)"
    }
}

/// 값이 함께 지워질 때의 확인 문구 (docs/design/secrets.md 「흐름」 삭제 · 복구, #1507). 값을 가리키던 「항목 › 필드」만 보이고 값 내용은 없다.
public enum ValueRemovalNotice {
    /// 항목을 지울 때: 그 항목만 쓰던 값(값마다 경로 하나). 값은 삭제 예정 10분이 지나 삭제가 확정될 때 함께 지워진다.
    public static func itemDeletion(_ paths: [String]) -> String {
        "이 항목만 쓰는 값 \(paths.count)개도 함께 지워집니다: \(ValuePath.summary(paths))"
    }

    /// 저장으로 필드가 다른 값을 가리키거나 없어져 마지막 참조가 사라지는 값(값마다 경로 하나).
    public static func lastReference(_ paths: [String]) -> String {
        "더 쓰는 곳이 없는 값 \(paths.count)개가 함께 지워집니다: \(ValuePath.summary(paths))"
    }
}

// MARK: 용도 다시 맞추기 (#1507)

extension PurposeChange {
    /// 후보 한 줄: 「항목 · 필드 「이름」: 암호 → 앱키」. 값은 없다.
    public func line(in contents: VaultContents) -> String {
        let item = contents.item(id: itemID).map(ItemLabel.text) ?? ""
        return "\(item) · 필드 「\(fieldName)」: \(current.label) → \(suggested.label)"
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
        if let adapter = deliveryAdapter, !AdapterRegistration.builtins.contains(where: { $0.id == adapter }) {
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
        registry.first { $0.id == kind }?.displayName ?? kind.rawValue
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

/// 항목을 열면 먼저 뜨는 조회 화면. 필드 이름 · 용도 · 값(암호 · 앱키 · 시크릿 · 파일 키는 가림) · 참조 · 어댑터 · 위임 · 인증 방식 유무 · 터널.
public struct ItemOverview: Equatable {
    public struct FieldLine: Equatable {
        public let name: String
        public let purpose: String
        /// 보이는 값. 가리는 용도(암호 · 앱키 · 시크릿)와 파일 키는 nil 이고 화면은 hiddenValue 로 가린다 (#1552).
        public let value: String?
        /// 다른 필드도 가리키는 값이면 「함께 바뀌는 곳: 항목 › 필드 외 N」 (#1507).
        public let reference: String?
        /// 줄에 「복사」를 둔다: 텍스트 필드이고 항목이 삭제 예정이 아니다. 파일 키는 복사하지 않는다 (#1479, #1507).
        public let canCopy: Bool
    }

    public let title: String
    /// 항목에 붙인 태그를 태그 순서대로 (#1571).
    public let tags: [VaultTag]
    public let kind: String
    public let adapter: String
    public let fields: [FieldLine]
    public let delegations: [String]
    public let authScheme: String
    public let tunnel: String?
    /// 「암호 앱에도 있음」을 켠 항목의 줄 (#1509).
    public let passwordsApp: String?
    public let deletion: String?

    /// 가린 값의 자리 표시.
    public static let hiddenValue = "••••••"

    public static func make(_ item: VaultItem, in contents: VaultContents, at now: Date) -> ItemOverview {
        let registry = contents.adapterRegistry
        let fields = item.fields.map { field -> FieldLine in
            let others = ValuePath.others(ofValue: field.valueID, in: contents, excluding: item.id, field: field.name)
            let stored = contents.value(id: field.valueID)
            let shown = field.purpose.hidesValue || stored?.isFile != false ? nil : stored?.content
            return FieldLine(name: field.name, purpose: field.purpose.label, value: shown,
                             reference: others.isEmpty ? nil : "함께 바뀌는 곳: \(ValuePath.summary(others))",
                             canCopy: FieldCopy.allows(field, of: item))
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
        return ItemOverview(title: ItemLabel.text(item), tags: contents.tags(of: item), kind: item.credentialKind.label, adapter: adapter, fields: fields,
                            delegations: delegations, authScheme: item.authScheme == nil ? "인증 방식 없음" : "인증 방식 있음",
                            tunnel: tunnel, passwordsApp: item.inPasswordsApp ? "있음 · 계정 · 암호를 바꾸면 알림" : nil, deletion: deletion)
    }
}

// MARK: 상태 · 설정

/// 셸에 알리는 상태 한 줄 (#1488). 셸의 화면에 보이고 같은 로그인 세션의 다른 프로세스도 볼 수 있어, 정해진 문구만 둔다.
/// 사람이 할 일이 있으면 잠김 · 열림보다 먼저 알린다.
public enum VaultStatusLine: CaseIterable {
    case missing
    case needsRecovery
    case accessibilityOff
    case locked
    case unlocked

    public static func of(vaultExists: Bool, lock: VaultLock.State, accessibilityTrusted: Bool) -> VaultStatusLine {
        guard vaultExists else { return .missing }
        if lock == .needsRecovery { return .needsRecovery }
        guard accessibilityTrusted else { return .accessibilityOff }
        return lock == .locked ? .locked : .unlocked
    }

    public var text: String {
        switch self {
        case .missing: return "금고가 없습니다"
        case .needsRecovery: return "복구 코드로 금고를 열어야 합니다"
        case .accessibilityOff: return "손쉬운 사용이 꺼져 있습니다"
        case .locked: return "금고 잠김"
        case .unlocked: return "금고 열림"
        }
    }
}

/// 설정 화면(금고 윈도우의 톱니바퀴)의 섹션. 자주 쓰지 않는 것만 모은다. 뒤에 다른 앱의 설정 페이지로 옮겨 갈 수 있게 섹션마다 독립된 화면이다.
public enum SettingsSection: String, CaseIterable, Identifiable {
    case vault
    case tags
    case backup
    case agent
    case adapter

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .vault: return "금고"
        case .tags: return "태그"
        case .backup: return "백업"
        case .agent: return "에이전트"
        case .adapter: return "어댑터"
        }
    }
}

/// 금고 윈도우의 에이전트 조치 안내 줄. 사람이 할 일이 있을 때만 있다.
/// 알림 권한이 꺼진 것은 알리지 않는다 (#1552): 실행은 이미 Touch ID 또는 암호로 승인받아, 같은 내용의 알림이 없어도 할 일이 없다.
public enum AgentAttention: Equatable {
    /// 등록한 프로그램의 실행 파일이 바뀌어 다시 확인해야 실행된다.
    case adapterNeedsReconfirmation(String)

    public static func evaluate(reconfirm: [String]) -> AgentAttention? {
        reconfirm.first.map(AgentAttention.adapterNeedsReconfirmation)
    }

    public var line: String {
        switch self {
        case .adapterNeedsReconfirmation(let name): return "어댑터 「\(name)」 다시 확인 필요 · 금고 설정 › 어댑터"
        }
    }

    public var section: SettingsSection {
        switch self {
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
         "\(item) 요청을 실행하지 않았습니다. 실행 파일이 등록 때와 다릅니다. 금고 설정 › 어댑터에서 「다시 확인」(Touch ID)")
    }
}

/// 인증 방식 저장 확인 문구 (docs/design/secrets.md 「흐름」 에이전트 요청). 기본 주소와 자리(용도 → 위치 · 이름)만 보이고 값은 없다.
/// Touch ID 확인 대화상자의 이유 문구로 쓴다. 에이전트가 제안한 것과 편집 화면에서 고친 것이 같은 문구다.
public enum AuthSchemePrompt {
    public static func reason(item: String, scheme: AuthScheme) -> String {
        let places = scheme.placements.map { place in
            if let password = place.basicPassword { return "\(place.purpose.label) · \(password.label) → Basic 인증" }
            return "\(place.purpose.label) → \(locationLabel(place.location)) \(place.name)"
        }.joined(separator: ", ")
        // 토큰 발급은 값(암호 등)을 발급 주소로 보낸다. 사람이 그 주소를 보고 확인하게 주소 · 넣을 헤더를 함께 보인다(ADR-0059 남는 위험).
        let token = scheme.token.map { " · 토큰 발급 \($0.effectiveMethod) \($0.url) → \($0.header)" } ?? ""
        return "이 인증 방식을 저장할까요: \(item) · \(scheme.baseURL) · \(places)\(token)"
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
                return AdapterRow(kind: registration.id, name: registration.displayName, detail: "앱에 포함", isBuiltin: true,
                                  needsReconfirmation: false)
            }
            var detail = ""
            if case .sha256(let path, _) = registration.pin { detail = path }
            let actions = registration.actions.map { "\($0.name)(\(accessLabel($0.access)))" }.joined(separator: ", ")
            if !actions.isEmpty { detail += " · 동작: \(actions)" }
            return AdapterRow(kind: registration.id, name: registration.displayName, detail: detail, isBuiltin: false,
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

// MARK: 목록 이름

/// 목록 · 조회 화면의 항목 이름. 북마크처럼 환경 · 이름만 보인다. 목적지는 덧붙이지 않는다 (#1472).
public enum ItemLabel {
    public static func text(_ item: VaultItem) -> String {
        item.environment.isEmpty ? item.name : "\(item.environment) · \(item.name)"
    }
}

// MARK: 입력 · 복사 (docs/design/secrets.md 「흐름」 단축키 입력, #1507)

/// 금고 윈도우 항목 줄의 「입력」 버튼. 입력은 이 버튼으로만 한다. 키보드로 고르는 입력 전용 목록은 없다.
public enum InputButton: Equatable {
    /// 버튼을 두지 않는다: 삭제 예정이거나, 입력 순서에 입력할 필드가 없다.
    case hidden
    /// 윈도우를 단축키로 열었는지 탭 · Finder 로 열었는지 구분하지 않고 켠다. 입력란에 커서를 두는 것은 사람 몫이다.
    case enabled

    public static func of(_ item: VaultItem) -> InputButton {
        item.deletionRequestedAt == nil && typesAnyField(item) ? .enabled : .hidden
    }

    /// 입력 순서가 가리키는 필드가 하나라도 있다. Tab · Enter 만 있으면 입력할 것이 없다.
    /// 파일 키만 있는 항목은 그 키를 붙여 넣는다(VaultItem.deliveryOrder, #1544).
    private static func typesAnyField(_ item: VaultItem) -> Bool {
        item.deliveryOrder.contains { step in
            guard case .field(let name) = step else { return false }
            return item.field(named: name) != nil
        }
    }

    public static let help = "입력: Nook 윈도우를 내리고, 바로 전에 쓰던 앱의 입력란에 입력 순서대로 입력합니다"
}

/// 앞에 온 앱을 입력할 앱으로 기억할지.
public enum InputTarget {
    /// Nook 의 앱(셸 · 이 앱 · 다른 모듈)은 기억하지 않고 그 전에 쓰던 앱을 그대로 둔다. Nook 을 어디서 열든 「입력」이 칠 곳은 바로 전에 쓰던 앱이다.
    public static func remembers(_ front: AppIdentity?, own: AppIdentity, nookBundleIDs: Set<String>) -> Bool {
        guard let front, !FrontAppGuard.isOwn(front, own: own) else { return false }
        return front.bundleID.map { !nookBundleIDs.contains($0) } ?? true
    }
}

/// 「입력」을 누른 뒤 Nook 윈도우를 내리고 나서의 판정. 기억한 앱이 그대로 앞일 때만 타이핑한다(FrontAppGuard).
public enum InputDecision: Equatable {
    case type
    case noTarget
    case frontAppChanged
    /// Tab 뒤에도 커서가 같은 입력란에 있어 치다가 멈췄다 (#1509). decide 가 아니라 타이핑 결과에서 온다.
    case focusStuck

    public static func decide(remembered: AppIdentity?, current: AppIdentity?, own: AppIdentity) -> InputDecision {
        guard let remembered else { return .noTarget }
        return FrontAppGuard.allowsTyping(remembered: remembered, current: current, own: own) ? .type : .frontAppChanged
    }

    /// 입력하지 않았을 때 알리는 문구(제목 · 설명). 타이핑하면 알리지 않는다.
    /// 다른 앱의 입력란을 누르면 그 앱을 기억하므로, 열려 있는 윈도우에서 「입력」만 다시 누르면 된다.
    public func notice() -> (title: String, detail: String)? {
        switch self {
        case .type:
            return nil
        case .noTarget:
            return ("입력하지 않았습니다.", "입력할 앱을 아직 모릅니다. 원하는 입력란에 커서를 둔 뒤 「입력」을 다시 눌러 주세요.")
        case .frontAppChanged:
            return ("입력하지 않았습니다.", "앞에 있는 앱이 Nook 을 열기 전에 쓰던 앱과 다릅니다. 원하는 입력란에 커서를 둔 뒤 「입력」을 다시 눌러 주세요.")
        case .focusStuck:
            return ("입력을 멈췄습니다.", "Tab 을 눌러도 커서가 다음 입력란으로 가지 않습니다. 그 앱을 닫았다가 다시 열어 첫 입력란에 커서를 둔 뒤 「입력」을 다시 눌러 주세요. 그래도 같으면 나머지 필드는 조회 화면의 「복사」로 넣어 주세요.")
        }
    }
}

/// 조회 화면의 「복사」 대상. 텍스트 필드만, 삭제 예정이 아닌 항목만이다. 값은 SecretClipboard.copyField 로만 나간다.
public enum FieldCopy {
    public static func allows(_ field: VaultItem.Field, of item: VaultItem) -> Bool {
        item.deletionRequestedAt == nil && !field.isFile
    }

    /// 복사한 뒤 조회 화면에 보이는 토스트 (#1564). 필드 이름만 있고 값은 없다.
    public static func notice(_ fieldName: String) -> String {
        "복사했습니다: \(fieldName) · 60초 뒤 지웁니다"
    }
}


/// 같은 항목의 편집 화면과 참조 추가 윈도우를 함께 열지 않는다 (#1507). 편집 저장은 항목 전체를 덮어써서,
/// 열어 둔 편집 화면이 그사이 참조 추가로 더한 필드를 조용히 지운다. 열린 쪽이 같은 항목이면 새로 열지 않는다.
public enum SameItemWindows {
    public static func conflicts(open: UUID?, requested: UUID) -> Bool {
        open == requested
    }

    public static let message = "이 항목을 고치는 다른 윈도우가 열려 있습니다"
    public static let detail = "열려 있는 윈도우에서 먼저 저장하거나 닫은 뒤 다시 여세요. 둘을 함께 저장하면 먼저 저장한 내용이 지워집니다."
}
