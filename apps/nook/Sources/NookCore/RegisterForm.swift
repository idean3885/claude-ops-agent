import Foundation

/// 등록 · 편집 화면의 입력 값 (#1426, #1466, #1472, #1479, #1485). 값은 화면 입력으로만 받는다.
/// 편집 화면은 이름 · 필드 줄 N개(텍스트 · 파일 키, 필드마다 용도 · 순서) · 메모 · 어댑터 · 인증 방식 · 터널 ·
/// 어댑터별 AI 위임을 받는다 (#1485). 다른 항목의 값을 가리키는 필드는 조회 화면의
/// 「참조 추가」가 더한다(ReferenceBoard, #1507).
/// 환경 · 목적지 · 입력 순서는 화면에서 정하지 않고, 수정이면 저장돼 있던 것을 그대로 저장한다.
/// 줄은 금고의 값을 참조한다(#1485). 줄에 새로 넣은 값의 이름은 필드 이름이고, 수정으로 연 줄은 값 이름을 그대로 둔다(#1507).
/// 수정으로 연 줄의 값을 바꾸면 그 값을 바꾸는 것이라 같은 값을 참조하는 모든 항목에 반영되고,
/// 바꾸지 않은 줄은 값을 다시 쓰지 않고 참조만 남긴다. 화면이 열린 사이 다른 항목에서 바꾼 값을 옛 값으로 덮지 않는다.
/// 수정으로 열 때 비밀 텍스트 키의 값은 화면에 채우지 않는다(지금 비밀 값이 화면에 나오지 않게).
/// 비워 둔 채 저장하면 저장돼 있던 값을 그대로 둔다. 회전이 키마다 수정 화면에서 이뤄져, 키 A 만 바꿔 저장할 때
/// 비워 둔 키 B 가 빈 값으로 덮이면 안 된다 (#1472). 바꾸려면 입력하고, 빈 값으로 만들려면 그 키를 지운다.
/// 파일 키도 다시 고르지 않으면 그대로 둔다. 다시 고르려면 원본 파일이 있어야 하는데, 원본은 첫 실행 성공 뒤 지웠을 수 있다.
public struct RegisterForm: Equatable {
    public var title: String
    /// 새 항목 화면에서 고른 종류 (#1558). 있으면 필드는 그 종류의 것으로 정해져 있다. 수정이면 nil 이다.
    public private(set) var chosenKind: CredentialKind?
    /// 수정이면 그 항목의 id. 저장하면 같은 항목을 바꾼다.
    public var editingID: UUID?
    /// 수정이면 저장돼 있던 환경, 새 항목은 빈 값. 등록 화면은 바꾸지 않는다 (#1472).
    public private(set) var environment: String
    public var name: String
    /// 수정이면 저장돼 있던 목적지, 새 항목은 없음. 등록 화면은 바꾸지 않는다 (#1472).
    public private(set) var destination: VaultItem.Destination
    public var fields: [Row]
    public private(set) var inputOrder: [VaultItem.InputStep]
    /// 들어 있는 카테고리 (ADR-0064).
    public var categoryID: UUID?
    /// 수정으로 열 때 입력 순서에 없던 칸. 저장할 때 끝에 더하지 않아 저장된 입력 순서를 지킨다.
    private var unorderedFieldNames: Set<String>
    /// 호스트 같은 부가 정보를 적는 자유 텍스트.
    public var memo: String
    /// 어댑터별 위임 (#1483, #1485). 수정으로 열면 저장돼 있던 것이다. 저장할 때 이 항목에서 뜻이 있는 어댑터(delegationTargets)의
    /// 위임만 쓰고, 뜻이 없어진 SSH 위임은 지운다. 쓰기는 화면이 Touch ID 를 받은 뒤 requestWrite 로만 켠다.
    public private(set) var delegations: [AdapterKind: Delegation]
    /// 인증 방식 편집 (#1485). nil 이면 인증 방식이 없다. 저장된 것과 달라지면 저장 전에 Touch ID 를 받는다(authSchemeChanged).
    public var authSchemeDraft: AuthSchemeDraft?
    private var loadedAuthScheme: AuthScheme?
    /// 에이전트 요청에 쓸 어댑터. nil 이면 항목 종류로 정한다(SSH 자격 증명 → SSH, API 자격 증명 → API 통신).
    public var adapter: AdapterKind?
    /// 터널 너머 API (#1485). nil 이면 터널이 없다.
    public var tunnel: TunnelDraft?
    /// 「암호 앱에도 있음」 (#1509). 암호 필드가 없으면 저장할 때 끈다(offersPasswordsApp).
    public var inPasswordsApp = false
    /// 수정으로 열 때 금고 값마다 그 값을 가리키는 「항목 › 필드」(이 항목 포함, #1507). 다른 곳도 가리키는 값을 바꾸면 함께 바뀌는 곳을 보인다.
    private var valueUsers: [UUID: [String]]
    /// 수정으로 열 때의 항목 경로(「환경/이름」). 줄이 가리키던 자기 자리 「항목 › 필드」를 함께 바뀌는 곳에서 뺄 때 쓴다.
    private var loadedReference: String
    /// 「생성」으로 만든 값. 이 값이 칸에 남아 있으면 저장하지 않고 닫기 전에 묻는다.
    private var generatedValues: Set<String>
    /// 이번에 고른 파일. 저장하면 원본 경로를 「원본 남음」으로 기억한다 (#1479).
    public private(set) var pickedFiles: [PickedFile]
    /// 이번에 붙여 넣은 파일 키 값(내용 바이트의 base64, #1544). 원본 파일이 없어 「원본 남음」 기억은 남기지 않는다.
    private var pastedValues: [String] = []
    /// 수정으로 열 때 이 항목의 「원본 남음」 기억. 칸 이름을 바꾸면 따라가고, 줄을 지우면 빠진다.
    private var carriedOriginals: [RemainingOriginal]
    /// 줄마다 수정으로 열 때 그 줄이 참조하던 값. 비밀 텍스트는 화면에 내지 않고, 그 줄을 비워 저장하면 이 값을 그대로 참조한다.
    /// 값이 이것과 같으면 다시 쓰지 않는다. fields 와 같은 순서이고 새 줄은 nil 이다. 줄을 더하고 지우는 것은 아래 함수만 해서 순서가 어긋나지 않는다.
    private var loadedValues: [VaultValue?]

    /// 등록 화면의 「키 이름 · 값」 한 줄. 수정으로 열면 금고 값의 id 를 기억한다.
    public struct Row: Equatable {
        public var name: String
        public var value: String
        public var isSecret: Bool
        public var kind: VaultValue.Kind
        /// 파일 키의 원래 파일 이름. 텍스트 줄은 nil 이다.
        public var fileName: String?
        /// 용도. nil 이면 저장할 때 종류 · 비밀 여부 · 이름으로 정한다(Purpose.inferred).
        public var purpose: Purpose?
        /// 수정으로 연 줄이 참조하던 값. 새 줄은 nil 이다.
        public fileprivate(set) var valueID: UUID?
        /// 수정으로 열 때의 필드 이름. 이름을 고쳐도 그대로다. 새 줄은 nil 이다.
        fileprivate var loadedName: String?
        /// 새 항목에서 연결한 기존 값 (#1558). 있으면 값을 새로 만들지 않고 그 값을 가리킨다.
        public fileprivate(set) var link: ValueLink?
        /// 이 필드의 암호를 만든 생성 규칙 (ADR-0062 결정 7).
        public var passwordRule: PasswordRule?

        public init(name: String, value: String, isSecret: Bool) {
            self.name = name
            self.value = value
            self.isSecret = isSecret
            kind = .text
            fileName = nil
            purpose = nil
            valueID = nil
            loadedName = nil
        }

        /// 파일 키 줄. 값은 내용 바이트의 base64 이고 늘 비밀이다.
        public static func file(name: String, contents: Data, fileName: String) -> Row {
            var row = Row(name: name, value: contents.base64EncodedString(), isSecret: true)
            row.kind = .file
            row.fileName = fileName
            row.purpose = .fileKey
            return row
        }

        fileprivate init(_ field: VaultItem.Field, stored: VaultValue) {
            name = field.name
            value = stored.content
            isSecret = stored.isSecret
            kind = stored.kind
            fileName = stored.fileName
            purpose = field.purpose
            valueID = stored.id
            loadedName = field.name
            passwordRule = field.passwordRule
        }

        public var isFile: Bool { kind == .file }

        /// 파일 키의 내용 바이트. 텍스트 줄이면 nil 이다.
        public var fileContents: Data? {
            isFile ? Data(base64Encoded: value) : nil
        }
    }

    /// 파일 키 크기 상한. PEM · 인증서 키는 수 KiB 이다. 큰 파일은 금고와 백업 사본을 함께 불린다.
    public static let fileKeyLimit = 64 * 1024

    /// 이번에 고른 파일 하나. 원본 경로는 「원본 남음」 기억(RemainingOriginals, 앱 로컬)에만 두고 금고에 저장하지 않는다.
    public struct PickedFile: Equatable {
        public let source: URL
        public let fileName: String
        public let size: Int
        fileprivate let encoded: String
    }

    public enum FileKeyRejection: Error, Equatable {
        /// 파일이 크기 상한(fileKeyLimit)보다 크다.
        case tooLarge
        /// 붙여 넣은 글에 키 블록(-----BEGIN ~ -----END)이 없거나 둘 이상이다 (#1544).
        case noKeyBlock
    }

    /// 붙여 넣은 파일 키 줄에 보이는 이름. 원본 파일이 없다.
    public static let pastedFileName = "붙여 넣은 키"

    /// 「항목 등록」: 빈 이름과 빈 텍스트 키 한 줄로 연다. 환경은 빈 값, 목적지는 없음이다.
    public static var new: RegisterForm {
        RegisterForm(title: "항목 등록", editingID: nil, environment: "", name: "", destination: .none,
                     fields: [Self.newTextKey], inputOrder: [], unorderedFieldNames: [], memo: "",
                     delegations: [:], authSchemeDraft: nil, loadedAuthScheme: nil, adapter: nil, tunnel: nil,
                     valueUsers: [:], loadedReference: "", generatedValues: [], pickedFiles: [], carriedOriginals: [], loadedValues: [nil])
    }

    /// 「항목 등록」 (#1558): 고른 종류의 정해진 필드로 연다.
    public static func creating(_ kind: CredentialKind) -> RegisterForm {
        var form = RegisterForm.new
        form.choose(kind)
        return form
    }

    /// 종류를 바꾼다. 같은 용도의 필드에 이미 넣은 값 · 연결은 옮기고, 나머지는 버린다.
    public mutating func choose(_ kind: CredentialKind) {
        guard editingID == nil, chosenKind != kind else { return }
        var filled = zip(fields, loadedValues).filter { !$0.0.value.isEmpty || $0.0.link != nil }
        let rows = kind.fields.map { field -> (Row, VaultValue?) in
            if let index = filled.firstIndex(where: { $0.0.purpose == field.purpose }) {
                var kept = filled.remove(at: index)
                kept.0.name = field.name
                return kept
            }
            return (Self.emptyRow(field), nil)
        }
        chosenKind = kind
        fields = rows.map(\.0)
        loadedValues = rows.map(\.1)
    }

    private static func emptyRow(_ field: KindField) -> Row {
        var row = Row(name: field.name, value: "", isSecret: true)
        row.kind = field.purpose == .fileKey ? .file : .text
        row.purpose = field.purpose
        return row
    }

    /// 이 필드가 연결할 수 있는 값. 파일 키는 파일끼리, 텍스트는 텍스트끼리다. 다른 필드가 이미 연결한 값은 뺀다
    /// (같은 값을 두 번 가리키면 한쪽만 고쳐도 둘 다 바뀐다). 용도가 같은 것이 앞에 온다.
    public func linkChoices(at index: Int, from links: [ValueLink]) -> (same: [ValueLink], other: [ValueLink]) {
        guard fields.indices.contains(index) else { return ([], []) }
        let used = Set(fields.compactMap { $0.link?.valueID })
        let usable = links.filter { $0.isFile == fields[index].isFile && !used.contains($0.valueID) }
        let purpose = purpose(at: index)
        return (usable.filter { $0.purpose == purpose }, usable.filter { $0.purpose != purpose })
    }

    /// 새 항목의 필드를 기존 값에 연결한다. 넣었던 값은 버린다. 저장하면 값을 복사하지 않고 같은 값을 가리킨다.
    public mutating func link(_ link: ValueLink, stored: VaultValue, at index: Int) {
        guard chosenKind != nil, fields.indices.contains(index), stored.id == link.valueID, stored.isFile == fields[index].isFile else { return }
        fields[index].value = stored.isFile ? stored.content : ""
        fields[index].isSecret = stored.isSecret
        fields[index].fileName = stored.fileName
        fields[index].valueID = stored.id
        fields[index].link = link
        loadedValues[index] = stored
    }

    /// 연결을 풀고 빈 필드로 돌아간다. 기존 값은 그대로다.
    public mutating func unlink(at index: Int) {
        guard fields.indices.contains(index), fields[index].link != nil else { return }
        fields[index] = Self.emptyRow(KindField(fields[index].name, purpose(at: index)))
        loadedValues[index] = nil
    }

    /// 연결한 값의 「항목 › 필드」. 저장 전에 무엇을 가리키게 되는지 확인받을 때 쓴다.
    public var linkedPaths: [String] { fields.compactMap { $0.link?.path } }

    /// 새 항목에서 채우지 않은 필드를 뺀 것. 고른 종류에 필요한 필드가 없으면 저장하지 않는다.
    private func droppingEmptyFields() throws -> RegisterForm {
        guard let chosenKind else { return self }
        var form = self
        form.chosenKind = nil
        for index in fields.indices.reversed() where fields[index].value.isEmpty && fields[index].link == nil {
            form.removeField(at: index)
        }
        guard !form.fields.isEmpty, form.credentialKind == chosenKind else { throw IncompleteKind(kind: chosenKind) }
        return form
    }

    /// 고른 종류에 필요한 필드가 비었다.
    public struct IncompleteKind: Error, Equatable {
        public let kind: CredentialKind
    }

    /// 새 텍스트 키는 비밀이다. 보이는 칸으로 받을 값(아이디 등)도 가려져 있을 뿐 저장 · 입력은 같다.
    private static var newTextKey: Row {
        Row(name: "", value: "", isSecret: true)
    }

    /// 항목 줄의 수정: 그 항목과 그 항목이 참조하는 금고 값으로 채운다. 비밀 텍스트 키 값은 화면에서 비우고(참조는 따로 둔다),
    /// 파일 키는 그대로 둔다. originals 는 그 항목의 「원본 남음」 기억이다.
    /// 값을 찾지 못한 칸은 빈 새 줄로 연다.
    public static func replacing(_ item: VaultItem, in contents: VaultContents,
                                 originals: [RemainingOriginal] = []) -> RegisterForm {
        var form = RegisterForm.new
        form.title = "항목 수정"
        form.editingID = item.id
        form.environment = item.environment
        form.name = item.name
        form.destination = item.destination
        let stored = item.fields.map { contents.value(id: $0.valueID) }
        form.fields = zip(item.fields, stored).map { field, value in
            guard let value else { return Row(name: field.name, value: "", isSecret: true) }
            var row = Row(field, stored: value)
            // 가리는 용도의 비밀 값만 비워 둔다. 계정 · 주소처럼 보이는 용도는 값을 채워 보인다 (#1552).
            if value.isSecret, !value.isFile, field.purpose.hidesValue { row.value = "" }
            return row
        }
        form.loadedValues = stored
        form.inputOrder = item.inputOrder
        form.categoryID = item.categoryID
        form.unorderedFieldNames = Set(item.fields.map(\.name)).subtracting(item.inputOrder.fieldNames)
        form.memo = item.memo ?? ""
        form.delegations = item.delegations
        form.authSchemeDraft = item.authScheme.map(AuthSchemeDraft.init)
        form.loadedAuthScheme = item.authScheme
        form.adapter = item.adapter
        form.tunnel = item.tunnel.map(TunnelDraft.init)
        form.inPasswordsApp = item.inPasswordsApp
        form.loadedReference = item.reference
        for valueID in Set(item.fields.map(\.valueID)) {
            form.valueUsers[valueID] = ValuePath.all(ofValue: valueID, in: contents)
        }
        form.carriedOriginals = originals.filter { $0.itemID == item.id && item.field(named: $0.fieldName)?.isFile == true }
        return form
    }

    /// 저장할 항목과 이번에 새로 넣거나 바꾸는 값을 만든다. 항목 검사(VaultItem.Rejection)를 통과해야 한다.
    /// 수정으로 연 줄의 값이 그대로면(비밀 텍스트를 비워 둔 줄 포함) 값을 넣지 않고 참조만 남긴다.
    public func build() throws -> ItemDraft {
        guard chosenKind == nil else { return try droppingEmptyFields().build() }
        if let blank = blankNewURLIndex {
            var form = self
            form.removeField(at: blank)
            return try form.build()
        }
        var values: [VaultValue] = []
        // 키 이름을 비워 두면 줄 순서로 「키N」을 쓴다.
        let named = fields.enumerated().map { offset, row -> VaultItem.Field in
            let trimmed = row.name.trimmingCharacters(in: .whitespaces)
            let name = trimmed.isEmpty ? Self.placeholderName(at: offset) : trimmed
            let purpose = row.purpose ?? Purpose.inferred(kind: row.kind, isSecret: row.isSecret, name: name)
            let loaded = loadedValue(at: offset)
            let valueID: UUID
            if let loaded, loaded.id == row.valueID, row.link != nil || keepsStoredValue(at: offset) || (loaded.kind == row.kind && loaded.content == row.value && loaded.isSecret == row.isSecret) {
                valueID = loaded.id
            } else {
                let keptName = loaded.flatMap { $0.id == row.valueID && $0.hasName ? $0.name : nil }
                let value = VaultValue(id: row.valueID ?? UUID(), name: keptName ?? name, kind: row.kind, content: row.value,
                                       isSecret: row.isSecret, fileName: row.fileName)
                values.append(value)
                valueID = value.id
            }
            return VaultItem.Field(name: name, purpose: purpose, valueID: valueID, passwordRule: row.passwordRule)
        }
        let trimmedMemo = memo.trimmingCharacters(in: .whitespacesAndNewlines)
        var saved = delegations
        let targets = delegationTargets
        for target in targets { saved[target] = delegation(for: target) }
        if !targets.contains(.ssh) { saved[.ssh] = nil }
        var item = VaultItem(id: editingID ?? UUID(), environment: environment.trimmingCharacters(in: .whitespaces),
                             name: name.trimmingCharacters(in: .whitespaces), destination: destination,
                             fields: named, inputOrder: completedInputOrder(named),
                             memo: trimmedMemo.isEmpty ? nil : memo, delegations: saved, authScheme: resolvedAuthScheme,
                             adapter: adapter, tunnel: try resolvedTunnel(),
                             inPasswordsApp: inPasswordsApp && offersPasswordsApp, categoryID: categoryID)
        item.inputOrder = item.typingOrder   // 줄을 옮겼으면 입력 순서도 옮긴 순서다.
        try item.validate()
        return ItemDraft(item: item, values: values)
    }

    /// 파일 키가 있어 SSH 위임 카드를 보일 때.
    public var hasFileKey: Bool {
        fields.contains(where: \.isFile)
    }

    /// SSH 위임 (#1483). 정한 것이 없으면 기본(읽기만)이다.
    public var sshDelegation: Delegation { delegation(for: .ssh) }

    /// SSH 「읽기」 체크. 끄고 켜는 데 Touch ID 를 받지 않는다.
    public mutating func setReadDelegated(_ on: Bool) {
        setRead(on, for: .ssh)
    }

    /// SSH 「쓰기」를 켠다. 화면이 Touch ID 를 받은 뒤에만 부른다. 그 시각부터 30분이다.
    public mutating func grantWrite(at now: Date) {
        delegations[.ssh, default: .default].grantWrite(at: now)
    }

    /// SSH 「쓰기」를 끈다. Touch ID 없이 끈다.
    public mutating func revokeWrite() {
        revokeWrite(for: .ssh)
    }

    public func delegation(for adapter: AdapterKind) -> Delegation {
        delegations[adapter] ?? .default
    }

    /// 어댑터 체크(「SSH」 · 「API 통신」 · 등록한 프로그램)는 읽기나 쓰기가 하나라도 켜져 있으면 켜진 것이다.
    public func isDelegated(_ adapter: AdapterKind, at now: Date) -> Bool {
        let delegation = delegation(for: adapter)
        return delegation.read || delegation.writeAllowed(at: now)
    }

    /// 어댑터 체크를 켜면 읽기(기본)를 켜고, 끄면 읽기 · 쓰기를 모두 끈다. Touch ID 를 받지 않는다(쓰기를 켜지 않는다).
    public mutating func setDelegated(_ on: Bool, for adapter: AdapterKind) {
        var delegation = delegation(for: adapter)
        delegation.read = on
        if !on { delegation.revokeWrite() }
        delegations[adapter] = delegation
    }

    public mutating func setRead(_ on: Bool, for adapter: AdapterKind) {
        delegations[adapter, default: .default].read = on
    }

    /// 「쓰기 (긴급, 30분 · Touch ID)」를 켜려 할 때. confirm 은 Touch ID 확인이고, 확인된 시각부터 30분이 켜진다.
    /// 거절이면 꺼진 채다. 켜졌는지를 돌려준다.
    @discardableResult
    public mutating func requestWrite(for adapter: AdapterKind, confirm: () -> Bool, now: () -> Date) -> Bool {
        guard confirm() else { return false }
        delegations[adapter, default: .default].grantWrite(at: now())
        return true
    }

    public mutating func revokeWrite(for adapter: AdapterKind) {
        delegations[adapter, default: .default].revokeWrite()
    }

    /// 줄의 용도: 고른 것, 없으면 저장할 때 정할 용도(Purpose.inferred).
    /// 값 칸을 가림 칸(눈 버튼)으로 그리는가. 비밀 값이면서 가리는 용도일 때다 (#1552).
    public func hidesValue(at index: Int) -> Bool {
        guard fields.indices.contains(index) else { return false }
        return fields[index].isSecret && purpose(at: index).hidesValue
    }

    public func purpose(at index: Int) -> Purpose {
        guard fields.indices.contains(index) else { return .general }
        let row = fields[index]
        let trimmed = row.name.trimmingCharacters(in: .whitespaces)
        return row.purpose ?? Purpose.inferred(kind: row.kind, isSecret: row.isSecret,
                                               name: trimmed.isEmpty ? Self.placeholderName(at: index) : trimmed)
    }

    /// 「암호 앱에도 있음」을 보일 항목: 암호 필드가 있다. 시스템 암호 앱은 웹사이트 · 계정 · 암호를 담는다 (#1509).
    public var offersPasswordsApp: Bool {
        fields.indices.contains { purpose(at: $0) == .password }
    }

    /// 텍스트 줄이 고를 수 있는 용도. 파일 키는 파일을 고른 줄만이다.
    public static let textPurposes = Purpose.allCases.filter { $0 != .fileKey }

    /// 용도로 정한 항목 종류 (VaultItem.credentialKind 와 같은 규칙).
    public var credentialKind: CredentialKind {
        CredentialKind.of(purposes: Set(fields.indices.map(purpose(at:))))
    }

    /// 에이전트 요청에 쓸 어댑터 (VaultItem.deliveryAdapter 와 같은 규칙).
    public var deliveryAdapter: AdapterKind? {
        adapter ?? credentialKind.deliveryAdapter
    }

    /// 이 항목에서 뜻이 있는 위임 어댑터 (VaultItem.delegationTargets 와 같은 규칙).
    public var delegationTargets: [AdapterKind] {
        VaultItem.delegationTargets(hasFileKey: hasFileKey, deliveryAdapter: deliveryAdapter)
    }

    /// 저장할 인증 방식. 기본 주소와 자리가 모두 비었으면 없음이다.
    public var resolvedAuthScheme: AuthScheme? {
        guard let draft = authSchemeDraft, !draft.isEmpty else { return nil }
        return draft.scheme
    }

    /// 인증 방식이 저장된 것과 다르다. 저장 전에 「이 인증 방식을 저장할까요」로 Touch ID 를 받는다(지우는 것은 묻지 않는다).
    public var authSchemeChanged: Bool {
        guard let scheme = resolvedAuthScheme else { return false }
        return scheme != loadedAuthScheme
    }

    private func resolvedTunnel() throws -> VaultItem.Tunnel? {
        guard let tunnel else { return nil }
        guard let via = tunnel.viaItemID else {
            if tunnel.remoteHost.trimmingCharacters(in: .whitespaces).isEmpty, tunnel.remotePort.trimmingCharacters(in: .whitespaces).isEmpty {
                return nil
            }
            throw VaultItem.Rejection.invalidTunnel
        }
        return VaultItem.Tunnel(viaItemID: via, remoteHost: tunnel.remoteHost.trimmingCharacters(in: .whitespaces),
                                remotePort: Int(tunnel.remotePort.trimmingCharacters(in: .whitespaces)) ?? 0)
    }

    /// 필드 줄을 위아래로 옮긴다. delta 는 -1(위) · +1(아래)이다. 저장하면 이 순서대로 입력한다(VaultItem.typingOrder).
    public mutating func moveField(at index: Int, by delta: Int) {
        let target = index + delta
        guard fields.indices.contains(index), fields.indices.contains(target) else { return }
        fields.swapAt(index, target)
        while loadedValues.count < fields.count { loadedValues.append(nil) }
        loadedValues.swapAt(index, target)
    }

    /// 수정으로 연 줄의 값을 이 줄 말고 가리키는 「항목 › 필드」. 이 줄의 값을 바꾸면 함께 바뀌는 곳이다. 새 줄은 빈 목록이다.
    public func sharedPlaces(at index: Int) -> [String] {
        guard let loaded = loadedValue(at: index), fields.indices.contains(index), fields[index].valueID == loaded.id else { return [] }
        let own = fields[index].loadedName.map { ValuePath.text(reference: loadedReference, field: $0) }
        return (valueUsers[loaded.id] ?? []).filter { $0 != own }
    }

    /// 「연결 끊기」 (#1552): 다른 곳도 가리키는 값에서 이 줄만 떼어, 같은 내용의 새 값을 가리키게 한다.
    /// 값은 자기만 아는 원자 단위라 내용을 비교하지 않고 새 id 를 만든다. 다른 곳은 지금 값을 그대로 쓴다. 저장해야 반영된다.
    /// 비워 둔 비밀 줄(「저장됨」)은 저장돼 있던 내용을 채워 새 값으로 옮긴다. 비워 둔 채 떼면 빈 값이 된다.
    public mutating func detachValue(at index: Int) {
        guard !sharedPlaces(at: index).isEmpty, let loaded = loadedValue(at: index) else { return }
        if keepsStoredValue(at: index) { fields[index].value = loaded.content }
        fields[index].valueID = nil
    }

    /// 이 줄을 「연결 끊기」로 뗐는가. 저장 전 안내에 쓴다.
    public func isDetached(at index: Int) -> Bool {
        fields.indices.contains(index) && fields[index].valueID == nil && loadedValue(at: index) != nil
    }

    /// 다른 곳도 가리키는 값을 이 줄에서 바꿨을 때의 안내. 「항목 › 필드」만 있고 값은 없다.
    public func sharedChangeNotice(at index: Int) -> String? {
        let places = sharedPlaces(at: index)
        guard !places.isEmpty, let loaded = loadedValue(at: index), !keepsStoredValue(at: index) else { return nil }
        let row = fields[index]
        guard row.value != loaded.content || row.isSecret != loaded.isSecret else { return nil }
        return "저장하면 함께 바뀝니다: \(ValuePath.summary(places))"
    }

    private func loadedValue(at index: Int) -> VaultValue? {
        loadedValues.indices.contains(index) ? loadedValues[index] : nil
    }

    /// 수정으로 연 비밀 텍스트 키를 비워 둔 줄. 저장하면 저장돼 있던 값이 남는다(화면 자리 표시 「저장됨 — 바꾸려면 입력」).
    public func keepsStoredValue(at index: Int) -> Bool {
        guard fields.indices.contains(index), !fields[index].isFile, fields[index].value.isEmpty,
              let loaded = loadedValue(at: index) else { return false }
        return loaded.isSecret && !loaded.isFile && loaded.id == fields[index].valueID
    }

    /// 키 이름 칸의 자리 표시이자 비워 저장할 때의 이름. 줄 순서로 1부터 센다.
    public static func placeholderName(at index: Int) -> String {
        "키\(index + 1)"
    }

    /// 입력 순서에 아직 없는 새 텍스트 키를 칸 순서대로 끝에 Tab · 칸으로 붙인 순서.
    /// 수정으로 열 때부터 순서에 없던 칸과 파일 키는 붙이지 않는다. 파일 키는 타이핑하지 않는다 (#1479).
    /// 저장할 때 바뀐 이름(앞뒤 공백 정리 · 빈 이름의 「키N」)은 입력 순서도 따라간다.
    private func completedInputOrder(_ named: [VaultItem.Field]) -> [VaultItem.InputStep] {
        func savedName(_ formName: String) -> String {
            fields.firstIndex { $0.name == formName }.map { named[$0].name } ?? formName
        }
        var order = inputOrder.map { step -> VaultItem.InputStep in
            if case .field(let formName) = step { return .field(name: savedName(formName)) }
            return step
        }
        let unordered = Set(unorderedFieldNames.map(savedName))
        var ordered = order.fieldNames
        for field in named where !field.isFile && !ordered.contains(field.name) && !unordered.contains(field.name) {
            if !order.isEmpty { order.append(.tab) }
            order.append(.field(name: field.name))
            ordered.insert(field.name)
        }
        return order
    }

    /// 「키 추가」: 빈 텍스트 키 한 줄. 저장할 때 입력 순서 끝에 Tab · 칸으로 붙는다.
    public mutating func addKey() {
        fields.append(Self.newTextKey)
        loadedValues.append(nil)
    }

    /// 「URL 추가」를 보일 때 (#1564): 로그인 항목에 주소가 아직 없다. 새 항목은 종류가 URL 필드를 이미 준다.
    public var offersURL: Bool {
        chosenKind == nil && credentialKind == .login
            && !fields.indices.contains { purpose(at: $0) == .address || fields[$0].name == KindField.loginURL.name }
    }

    /// 「URL 추가」: 이름 · 용도가 정해진 URL 한 줄. 비워 두면 저장하지 않는다.
    public mutating func addURL() {
        guard offersURL else { return }
        fields.append(Self.emptyRow(.loginURL))
        loadedValues.append(nil)
    }

    /// 로그인 항목에 더했지만 비워 둔 URL 줄. 저장된 URL 을 비운 줄은 아니다.
    private var blankNewURLIndex: Int? {
        guard credentialKind == .login else { return nil }
        return fields.indices.first {
            purpose(at: $0) == .address && loadedValue(at: $0) == nil
                && fields[$0].value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// 「파일 키 추가」: 고른 파일의 내용을 파일 키 한 줄로 더한다. 상한보다 크면 더하지 않는다.
    public mutating func addFileKey(contents: Data, fileName: String, source: URL) throws {
        guard contents.count <= Self.fileKeyLimit else { throw FileKeyRejection.tooLarge }
        // 이름 · 값이 모두 빈 텍스트 줄(새 항목의 첫 줄 등)은 파일 키로 바꿔 끼운다. 남기면 파일 키 위에 빈 줄이 생겼다 (#1479).
        for index in fields.indices.reversed() where isBlankTextRow(at: index) { removeField(at: index) }
        let field = Row.file(name: "", contents: contents, fileName: fileName)
        place(field)
        pickedFiles.append(PickedFile(source: source, fileName: fileName, size: contents.count, encoded: field.value))
    }

    /// 「붙여 넣기로 추가」 (#1544): 키 파일 없이 암호 관리 도구 등에서 복사한 글의 키 블록을 파일 키 한 줄로 더한다.
    /// 블록 앞뒤의 메모 줄은 버린다. 블록이 없거나 둘 이상이면 · 상한보다 크면 더하지 않는다.
    public mutating func addPastedFileKey(_ text: String) throws {
        guard let contents = FileKeyPaste.extract(text) else { throw FileKeyRejection.noKeyBlock }
        guard contents.count <= Self.fileKeyLimit else { throw FileKeyRejection.tooLarge }
        for index in fields.indices.reversed() where isBlankTextRow(at: index) { removeField(at: index) }
        let field = Row.file(name: "", contents: contents, fileName: Self.pastedFileName)
        place(field)
        pastedValues.append(field.value)
    }

    /// 파일 키 줄을 놓는다. 새 항목은 정해진 파일 키 필드를 채우고(다시 고르면 바꾼다), 수정은 줄을 더한다.
    private mutating func place(_ field: Row) {
        guard chosenKind != nil, let index = fields.firstIndex(where: \.isFile) else {
            fields.append(field)
            loadedValues.append(nil)
            return
        }
        var field = field
        field.name = fields[index].name
        fields[index] = field
        loadedValues[index] = nil
    }

    /// 파일 키 필드를 비운다(새 항목).
    public mutating func clearFileKey(at index: Int) {
        guard chosenKind != nil, fields.indices.contains(index), fields[index].isFile else { return }
        fields[index] = Self.emptyRow(KindField(fields[index].name, .fileKey))
        loadedValues[index] = nil
    }

    /// 이름 · 값이 모두 비고 저장된 값도 없는 텍스트 줄.
    private func isBlankTextRow(at index: Int) -> Bool {
        let field = fields[index]
        return !field.isFile && field.name.trimmingCharacters(in: .whitespaces).isEmpty
            && field.value.isEmpty && loadedValue(at: index) == nil
    }

    /// 이번에 고른 파일 키 줄인가. 아니면(수정으로 연 파일 키) 「저장됨」으로 보인다.
    public func isNewlyPicked(at index: Int) -> Bool {
        guard fields.indices.contains(index), fields[index].isFile else { return false }
        return pickedFiles.contains { $0.encoded == fields[index].value } || pastedValues.contains(fields[index].value)
    }

    /// 수정으로 연 파일 키 줄의 원본이 아직 디스크에 남아 있다(「원본 남음」). 그 키로 에이전트 요청이 성공하면 지울지 묻는다.
    public func originalRemains(at index: Int) -> Bool {
        guard fields.indices.contains(index), fields[index].isFile, !isNewlyPicked(at: index) else { return false }
        return carriedOriginals.contains { $0.fieldName == fields[index].name }
    }

    /// 저장한 뒤 기억할 「원본 남음」: 이번에 고른 파일과 수정으로 열 때부터 남아 있던 것 중,
    /// 금고에서 다시 읽은 항목(stored, 값은 contents)의 같은 줄에 같은 바이트의 파일 키가 있는 것만이다. 이름은 저장된 칸 이름을 따른다.
    /// 저장이 실패했거나 줄을 지웠으면 기억하지 않는다. 금고에 없는 키의 원본을 지우자고 하면 키를 잃는다.
    public func remainingOriginals(stored: VaultItem, in contents: VaultContents) -> [RemainingOriginal] {
        // 새 항목은 비운 필드를 빼고 저장해, 저장된 항목과 줄 번호를 맞춘 뒤 본다 (#1558).
        if chosenKind != nil { return (try? droppingEmptyFields().remainingOriginals(stored: stored, in: contents)) ?? [] }
        var seenPaths: Set<String> = []
        return fields.indices.compactMap { index -> RemainingOriginal? in
            let field = fields[index]
            guard field.isFile, stored.fields.indices.contains(index) else { return nil }
            let saved = stored.fields[index]
            guard saved.isFile, let savedValue = contents.value(id: saved.valueID), savedValue.isFile,
                  savedValue.content == field.value else { return nil }
            let source: (fileName: String, path: String)
            if let picked = pickedFiles.last(where: { $0.encoded == field.value }) {
                source = (picked.fileName, picked.source.path)
            } else if let carried = carriedOriginals.first(where: { $0.fieldName == field.name }) {
                source = (carried.fileName, carried.path)
            } else {
                return nil
            }
            guard seenPaths.insert(source.path).inserted else { return nil }
            return RemainingOriginal(itemID: stored.id, fieldName: saved.name, fileName: source.fileName, path: source.path)
        }
    }

    /// 「생성」: 새 값을 그 텍스트 키에 넣는다. 저장하지 않고 닫으면 묻는다.
    /// rule 은 그 값을 만든 규칙이고, 저장하면 필드에 남아 다음 생성에 쓴다 (ADR-0062 결정 7).
    public mutating func fillGenerated(_ value: String, rule: PasswordRule? = nil, at index: Int) {
        guard fields.indices.contains(index), !fields[index].isFile else { return }
        fields[index].value = value
        if let rule { fields[index].passwordRule = rule }
        generatedValues.insert(value)
    }

    /// 생성기를 연 필드의 지금 자리. 생성기가 떠 있는 동안 줄을 옮기거나 지울 수 있어, 자리가 아니라 이름으로 찾는다. 없으면 nil 이다.
    public func textFieldIndex(named name: String, near index: Int) -> Int? {
        if fields.indices.contains(index), fields[index].name == name, !fields[index].isFile { return index }
        return fields.firstIndex { $0.name == name && !$0.isFile }
    }

    /// 생성한 값이 아직 칸에 남아 있고 저장하지 않았다. 목적지에서 이미 그 값으로 바꿨다면 닫을 때 잃는다.
    /// 그 줄을 지웠거나 다른 값으로 덮었으면 묻지 않는다.
    public var hasUnsavedGeneratedValue: Bool {
        fields.contains { !$0.isFile && generatedValues.contains($0.value) }
    }

    /// 줄을 지우면 그 칸을 가리키던 입력 순서도 지운다. 남기면 저장 검사에서 걸린다. 저장 값도 함께 버린다.
    public mutating func removeField(at index: Int) {
        guard fields.indices.contains(index) else { return }
        let removedField = fields.remove(at: index)
        let removed = removedField.name
        if loadedValues.indices.contains(index) { loadedValues.remove(at: index) }
        if removedField.isFile { carriedOriginals.removeAll { $0.fieldName == removed } }
        inputOrder.removeAll { $0 == .field(name: removed) }
        unorderedFieldNames.remove(removed)
    }

    /// 키 이름을 바꾸면 그 칸을 가리키던 입력 순서도 새 이름을 따른다.
    public mutating func renameField(at index: Int, to newName: String) {
        guard fields.indices.contains(index) else { return }
        let oldName = fields[index].name
        guard oldName != newName else { return }
        fields[index].name = newName
        inputOrder = inputOrder.map { $0 == .field(name: oldName) ? .field(name: newName) : $0 }
        if unorderedFieldNames.remove(oldName) != nil { unorderedFieldNames.insert(newName) }
        if fields[index].isFile {
            carriedOriginals = carriedOriginals.map { $0.fieldName == oldName ? $0.renamed(to: newName) : $0 }
        }
    }
}

private extension Array where Element == VaultItem.InputStep {
    var fieldNames: Set<String> {
        Set(compactMap { if case .field(let name) = $0 { return name } else { return nil } })
    }
}

/// 편집 화면의 인증 방식 입력 (#1485). 기본 주소와 자리 목록(용도 · 헤더/경로/질의 · 이름 · 헤더 접두)이다. 값은 담지 않는다.
/// 토큰 발급(ADR-0059 결정 3)은 편집 화면에서 고치지 않고 연 그대로 저장한다. 에이전트 제안으로 들어와 사람이 확인해 저장한 것이다.
public struct AuthSchemeDraft: Equatable {
    public var baseURL: String
    public var placements: [AuthScheme.Placement]
    /// 연 인증 방식의 토큰 발급. 「지우기」로 인증 방식 전체를 지울 때만 사라진다.
    public private(set) var token: AuthScheme.TokenIssue?

    public init(baseURL: String = "", placements: [AuthScheme.Placement] = []) {
        self.baseURL = baseURL
        self.placements = placements
        token = nil
    }

    public init(_ scheme: AuthScheme) {
        self.init(baseURL: scheme.baseURL, placements: scheme.placements)
        token = scheme.token
    }

    public var isEmpty: Bool {
        baseURL.trimmingCharacters(in: .whitespaces).isEmpty && placements.isEmpty && token == nil
    }

    /// 앞뒤 공백을 걷고, 헤더가 아닌 자리 · 빈 접두는 접두 없음으로 둔다. 검사는 저장할 때 항목 검사가 한다.
    public var scheme: AuthScheme {
        AuthScheme(baseURL: baseURL.trimmingCharacters(in: .whitespaces), placements: placements.map { placement in
            if let password = placement.basicPassword { return .basic(account: placement.purpose, password: password) }
            let prefix = placement.prefix ?? ""
            return AuthScheme.Placement(purpose: placement.purpose, location: placement.location,
                                        name: placement.name.trimmingCharacters(in: .whitespaces),
                                        prefix: placement.location == .header && !prefix.isEmpty ? prefix : nil)
        }, token: token)
    }
}

/// 편집 화면에서 자리 한 줄의 종류. Basic 은 헤더의 한 모양이지만 사람은 따로 고른다 (#1529).
public enum PlacementKind: String, CaseIterable {
    case header
    case path
    case query
    case basic

    public var label: String {
        switch self {
        case .header: return AuthSchemePrompt.locationLabel(.header)
        case .path: return AuthSchemePrompt.locationLabel(.path)
        case .query: return AuthSchemePrompt.locationLabel(.query)
        case .basic: return "Basic"
        }
    }
}

extension AuthScheme.Placement {
    public var kind: PlacementKind {
        guard basicPassword == nil else { return .basic }
        switch location {
        case .header: return .header
        case .path: return .path
        case .query: return .query
        }
    }

    /// 종류를 바꾼다. Basic 이면 이름은 정해져 있고 계정 · 암호 쪽 용도를 항목의 필드에서 고른다. 다른 종류로 돌아오면 Basic 에서 쓰던 이름은 비운다.
    public mutating func change(to kind: PlacementKind, purposes: [Purpose]) {
        guard kind != self.kind else { return }
        if kind == .basic {
            let account = purposes.contains(.account) ? Purpose.account : purpose
            let password = [Purpose.secret, .password, .appKey].first { purposes.contains($0) && $0 != account }
            self = .basic(account: account, password: password ?? (account == .secret ? .password : .secret))
            return
        }
        if basicPassword != nil { name = "" }
        basicPassword = nil
        prefix = nil
        location = kind == .path ? .path : kind == .query ? .query : .header
    }
}

/// 편집 화면의 터널 입력 (#1485). SSH 자격 증명 항목 · 원격 호스트 · 포트(글자 그대로)다.
public struct TunnelDraft: Equatable {
    public var viaItemID: UUID?
    public var remoteHost: String
    public var remotePort: String

    public init(viaItemID: UUID? = nil, remoteHost: String = "", remotePort: String = "") {
        self.viaItemID = viaItemID
        self.remoteHost = remoteHost
        self.remotePort = remotePort
    }

    public init(_ tunnel: VaultItem.Tunnel) {
        self.init(viaItemID: tunnel.viaItemID, remoteHost: tunnel.remoteHost, remotePort: String(tunnel.remotePort))
    }
}

/// 등록 · 편집 화면을 닫을 때 물을지 (#1571). Esc 는 실수로 누르기 쉬워 입력한 것을 말없이 버리지 않는다.
public enum EditorClosing: Equatable {
    case close
    case confirm
    /// 생성한 값은 대상에서 이미 그 값으로 바꿨다면 닫는 순간 잃어 따로 알린다 (#1472).
    case confirmGenerated

    public static func of(_ form: RegisterForm, opened: RegisterForm) -> EditorClosing {
        guard form != opened else { return .close }
        return form.hasUnsavedGeneratedValue ? .confirmGenerated : .confirm
    }
}
