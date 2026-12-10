import Foundation

/// 등록 화면의 입력 값 (#1426, #1466, #1472, #1479). 값은 화면 입력으로만 받는다.
/// 등록 화면은 이름 하나 · 「키 이름 · 값」 줄 N개(텍스트 키 · 파일 키) · 메모 · 허용 명령 · SSH 위임(파일 키가 있을 때, #1483)만 받는다.
/// 환경 · 목적지 · 입력 순서 · 환경 변수 이름은 화면에서 정하지 않고, 수정이면 저장돼 있던 것을 그대로 저장한다.
/// 수정으로 열 때 비밀 텍스트 키의 값은 화면에 채우지 않는다(지금 비밀 값이 화면에 나오지 않게).
/// 비워 둔 채 저장하면 저장돼 있던 값을 그대로 둔다. 회전이 키마다 수정 화면에서 이뤄져, 키 A 만 바꿔 저장할 때
/// 비워 둔 키 B 가 빈 값으로 덮이면 안 된다 (#1472). 바꾸려면 입력하고, 빈 값으로 만들려면 그 키를 지운다.
/// 파일 키도 다시 고르지 않으면 그대로 둔다. 다시 고르려면 원본 파일이 있어야 하는데, 원본은 첫 실행 성공 뒤 지웠을 수 있다.
public struct RegisterForm: Equatable {
    public var title: String
    /// 수정이면 그 항목의 id. 저장하면 같은 항목을 바꾼다.
    public var editingID: UUID?
    /// 수정이면 저장돼 있던 환경, 새 항목은 빈 값. 등록 화면은 바꾸지 않는다 (#1472).
    public private(set) var environment: String
    public var name: String
    /// 수정이면 저장돼 있던 목적지, 새 항목은 없음. 등록 화면은 바꾸지 않는다 (#1472).
    public private(set) var destination: VaultItem.Destination
    public var fields: [VaultItem.Field]
    public private(set) var inputOrder: [VaultItem.InputStep]
    /// 수정으로 열 때 입력 순서에 없던 칸. 저장할 때 끝에 더하지 않아 저장된 입력 순서를 지킨다.
    private var unorderedFieldNames: Set<String>
    /// 호스트 같은 부가 정보를 적는 자유 텍스트.
    public var memo: String
    /// 허용 목록의 입력 줄 (#1468). 인자 앞부분은 공백으로 나눈 한 줄로 받는다.
    public var allowedCommands: [CommandDraft]
    /// 파일 키가 있을 때의 SSH 위임 (#1483). 저장 버튼이 다른 칸과 함께 금고에 쓴다. 파일 키가 없으면 저장하지 않는다.
    /// 쓰기는 화면이 지문을 받은 뒤 grantWrite 로만 켠다.
    public private(set) var sshDelegation: SSHDelegation
    /// 금고에 남아 있는 이 항목의 회전 보류 (#1472). 수정 화면이 그 칸 옆에 「넣기」로 보인다.
    public private(set) var pending: PendingSlot?
    /// 「생성」으로 만든 값. 이 값이 칸에 남아 있으면 저장하지 않고 닫기 전에 묻는다.
    private var generatedValues: Set<String>
    /// 이번에 고른 파일. 저장하면 원본 경로를 「원본 남음」으로 기억한다 (#1479).
    public private(set) var pickedFiles: [PickedFile]
    /// 수정으로 열 때 이 항목의 「원본 남음」 기억. 칸 이름을 바꾸면 따라가고, 줄을 지우면 빠진다.
    private var carriedOriginals: [RemainingOriginal]
    /// 줄마다 수정으로 열 때 저장돼 있던 비밀 텍스트 값. 화면에 내지 않고, 그 줄을 비워 저장하면 이 값을 쓴다.
    /// fields 와 같은 순서이고 새 줄은 nil 이다. 줄을 더하고 지우는 것은 아래 함수만 해서 순서가 어긋나지 않는다.
    private var storedSecrets: [String?]

    /// 파일 키 크기 상한. PEM · 인증서 키는 수 KiB 이다. 큰 파일은 금고와 백업 사본을 함께 불린다.
    public static let fileKeyLimit = 64 * 1024

    /// 허용 명령 한 줄의 입력 값. 실행 파일은 절대 경로, 인자 앞부분은 공백으로 나눈다(따옴표는 해석하지 않는다).
    public struct CommandDraft: Equatable {
        public var executable: String
        public var argumentPrefix: String

        public init(executable: String = "", argumentPrefix: String = "") {
            self.executable = executable
            self.argumentPrefix = argumentPrefix
        }

        public init(_ command: AllowedCommand) {
            executable = command.executable
            argumentPrefix = command.argumentPrefix.joined(separator: " ")
        }

        public var command: AllowedCommand {
            AllowedCommand(executable: executable.trimmingCharacters(in: .whitespaces),
                           argumentPrefix: argumentPrefix.split(whereSeparator: \.isWhitespace).map(String.init))
        }

        /// 셸 · env 를 넣으려 하면 등록 화면이 경고한다. 그 명령이 인자로 받은 아무 명령이나 실행하기 때문이다.
        public var runsArbitraryCommands: Bool { command.runsArbitraryCommands }
    }

    /// 금고의 회전 보류 한 칸. 값은 넣기 전까지 화면에 나오지 않는다.
    public struct PendingSlot: Equatable {
        public let fieldName: String
        fileprivate let value: String
    }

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
    }

    /// 「항목 등록…」: 빈 이름과 빈 텍스트 키 한 줄로 연다. 환경은 빈 값, 목적지는 없음이다.
    public static var new: RegisterForm {
        RegisterForm(title: "항목 등록", editingID: nil, environment: "", name: "", destination: .none,
                     fields: [Self.newTextKey], inputOrder: [], unorderedFieldNames: [], memo: "",
                     allowedCommands: [], sshDelegation: .default, pending: nil, generatedValues: [], pickedFiles: [], carriedOriginals: [],
                     storedSecrets: [nil])
    }

    /// 새 텍스트 키는 비밀이다. 보이는 칸으로 받을 값(아이디 등)도 가려져 있을 뿐 저장 · 입력은 같다.
    private static var newTextKey: VaultItem.Field {
        .init(name: "", value: "", isSecret: true)
    }

    /// 항목 줄의 수정: 그 항목으로 채운다. 비밀 텍스트 키 값은 화면에서 비우고(저장 값은 따로 둔다), 파일 키는 그대로 둔다.
    /// pending 은 금고에 남아 있는 그 항목의 회전 보류, originals 는 그 항목의 「원본 남음」 기억이다.
    public static func replacing(_ item: VaultItem, pending: PendingSecret? = nil,
                                 originals: [RemainingOriginal] = []) -> RegisterForm {
        var form = RegisterForm.new
        form.title = "항목 수정"
        form.editingID = item.id
        form.environment = item.environment
        form.name = item.name
        form.destination = item.destination
        form.fields = item.fields.map { field in
            guard field.isSecret, !field.isFile else { return field }
            var blanked = field
            blanked.value = ""
            return blanked
        }
        form.storedSecrets = item.fields.map { $0.isSecret && !$0.isFile ? $0.value : nil }
        form.inputOrder = item.inputOrder
        form.unorderedFieldNames = Set(item.fields.map(\.name)).subtracting(item.inputOrder.fieldNames)
        form.memo = item.memo ?? ""
        form.allowedCommands = item.allowedCommands.map(CommandDraft.init)
        form.sshDelegation = item.delegation
        form.carriedOriginals = originals.filter { $0.itemID == item.id && item.field(named: $0.fieldName)?.isFile == true }
        if let pending, pending.itemID == item.id,
           item.field(named: pending.fieldName).map({ !$0.isFile }) == true {
            form.pending = PendingSlot(fieldName: pending.fieldName, value: pending.value)
        }
        return form
    }

    /// 저장할 항목을 만든다. 항목 검사(VaultItem.Rejection)를 통과해야 한다.
    public func build() throws -> VaultItem {
        // 키 이름을 비워 두면 줄 순서로 「키N」을 쓴다. 환경 변수 이름을 비워 두면 기본 이름(키 이름에서 만든 것)을 쓴다.
        let named = fields.enumerated().map { offset, field -> VaultItem.Field in
            var field = field
            if !field.isFile, field.value.isEmpty, let stored = storedSecret(at: offset) { field.value = stored }
            let trimmed = field.name.trimmingCharacters(in: .whitespaces)
            field.name = trimmed.isEmpty ? Self.placeholderName(at: offset) : trimmed
            let environmentName = field.environmentName?.trimmingCharacters(in: .whitespaces) ?? ""
            field.environmentName = environmentName.isEmpty ? nil : environmentName
            return field
        }
        let commands = allowedCommands.map(\.command).filter { !$0.executable.isEmpty }
        let trimmedMemo = memo.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = VaultItem(id: editingID ?? UUID(), environment: environment.trimmingCharacters(in: .whitespaces),
                             name: name.trimmingCharacters(in: .whitespaces), destination: destination,
                             fields: named, inputOrder: completedInputOrder(named), allowedCommands: commands,
                             memo: trimmedMemo.isEmpty ? nil : memo,
                             sshDelegation: named.contains(where: \.isFile) ? sshDelegation : nil)
        try item.validate()
        return item
    }

    /// 파일 키가 있어 SSH 위임 카드를 보일 때.
    public var hasFileKey: Bool {
        fields.contains(where: \.isFile)
    }

    /// 「조회 · 터널링」 체크. 끄고 켜는 데 지문을 받지 않는다.
    public mutating func setReadDelegated(_ on: Bool) {
        sshDelegation.read = on
    }

    /// 「쓰기」 체크를 켠다. 화면이 지문을 받은 뒤에만 부른다. 그 시각부터 30분이다.
    public mutating func grantWrite(at now: Date) {
        sshDelegation.grantWrite(at: now)
    }

    /// 「쓰기」 체크를 끈다. 지문 없이 끈다.
    public mutating func revokeWrite() {
        sshDelegation.revokeWrite()
    }

    private func storedSecret(at index: Int) -> String? {
        storedSecrets.indices.contains(index) ? storedSecrets[index] : nil
    }

    /// 수정으로 연 비밀 텍스트 키를 비워 둔 줄. 저장하면 저장돼 있던 값이 남는다(화면 자리 표시 「저장됨 — 바꾸려면 입력」).
    public func keepsStoredValue(at index: Int) -> Bool {
        guard fields.indices.contains(index), !fields[index].isFile, fields[index].value.isEmpty else { return false }
        return storedSecret(at: index) != nil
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
        storedSecrets.append(nil)
    }

    /// 「파일 키 추가…」: 고른 파일의 내용을 파일 키 한 줄로 더한다. 상한보다 크면 더하지 않는다.
    public mutating func addFileKey(contents: Data, fileName: String, source: URL) throws {
        guard contents.count <= Self.fileKeyLimit else { throw FileKeyRejection.tooLarge }
        // 이름 · 값이 모두 빈 텍스트 줄(새 항목의 첫 줄 등)은 파일 키로 바꿔 끼운다. 남기면 파일 키 위에 빈 줄이 생겼다 (#1479).
        for index in fields.indices.reversed() where isBlankTextRow(at: index) { removeField(at: index) }
        let field = VaultItem.Field.file(name: "", contents: contents, fileName: fileName)
        fields.append(field)
        storedSecrets.append(nil)
        pickedFiles.append(PickedFile(source: source, fileName: fileName, size: contents.count, encoded: field.value))
    }

    /// 이름 · 값이 모두 비고 저장된 값도 없는 텍스트 줄.
    private func isBlankTextRow(at index: Int) -> Bool {
        let field = fields[index]
        return !field.isFile && field.name.trimmingCharacters(in: .whitespaces).isEmpty
            && field.value.isEmpty && storedSecret(at: index) == nil
    }

    /// 이번에 고른 파일 키 줄인가. 아니면(수정으로 연 파일 키) 「저장됨」으로 보인다.
    public func isNewlyPicked(at index: Int) -> Bool {
        guard fields.indices.contains(index), fields[index].isFile else { return false }
        return pickedFiles.contains { $0.encoded == fields[index].value }
    }

    /// 수정으로 연 파일 키 줄의 원본이 아직 디스크에 남아 있다(「원본 남음」). 그 키로 nook run 이 성공하면 지울지 묻는다.
    public func originalRemains(at index: Int) -> Bool {
        guard fields.indices.contains(index), fields[index].isFile, !isNewlyPicked(at: index) else { return false }
        return carriedOriginals.contains { $0.fieldName == fields[index].name }
    }

    /// 저장한 뒤 기억할 「원본 남음」: 이번에 고른 파일과 수정으로 열 때부터 남아 있던 것 중,
    /// 금고에서 다시 읽은 항목(stored)의 같은 줄에 같은 바이트의 파일 키가 있는 것만이다. 이름은 저장된 칸 이름을 따른다.
    /// 저장이 실패했거나 줄을 지웠으면 기억하지 않는다. 금고에 없는 키의 원본을 지우자고 하면 키를 잃는다.
    public func remainingOriginals(stored: VaultItem) -> [RemainingOriginal] {
        var seenPaths: Set<String> = []
        return fields.indices.compactMap { index -> RemainingOriginal? in
            let field = fields[index]
            guard field.isFile, stored.fields.indices.contains(index) else { return nil }
            let saved = stored.fields[index]
            guard saved.isFile, saved.value == field.value else { return nil }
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
    public mutating func fillGenerated(_ value: String, at index: Int) {
        guard fields.indices.contains(index), !fields[index].isFile else { return }
        fields[index].value = value
        generatedValues.insert(value)
    }

    /// 생성한 값이 아직 칸에 남아 있고 저장하지 않았다. 목적지에서 이미 그 값으로 바꿨다면 닫을 때 잃는다.
    /// 그 줄을 지웠거나 다른 값으로 덮었으면 묻지 않는다.
    public var hasUnsavedGeneratedValue: Bool {
        fields.contains { !$0.isFile && generatedValues.contains($0.value) }
    }

    /// 보류가 있는 칸의 줄 번호. 칸 이름이 바뀌면 nil 이다.
    public var pendingFieldIndex: Int? {
        guard let pending else { return nil }
        return fields.firstIndex { $0.name == pending.fieldName && !$0.isFile }
    }

    /// 「넣기」: 보류 값을 그 칸에 넣는다. 저장하면 금고의 보류가 지워진다(VaultContents.save).
    public mutating func insertPending() {
        guard let pending, let index = pendingFieldIndex else { return }
        fields[index].value = pending.value
    }

    /// 보류 값이 지금 그 칸에 들어 있다.
    public var pendingInserted: Bool {
        guard let pending, let index = pendingFieldIndex else { return false }
        return fields[index].value == pending.value
    }

    /// 줄을 지우면 그 칸을 가리키던 입력 순서도 지운다. 남기면 저장 검사에서 걸린다. 저장 값도 함께 버린다.
    public mutating func removeField(at index: Int) {
        guard fields.indices.contains(index) else { return }
        let removedField = fields.remove(at: index)
        let removed = removedField.name
        if storedSecrets.indices.contains(index) { storedSecrets.remove(at: index) }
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
