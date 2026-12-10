import Foundation

/// 에이전트 요청이 금고를 여는 자리. 앱은 LockedVault(금고 파일 + 지문 잠금)를, 테스트는 가짜를 쓴다.
public protocol AgentVault: AnyObject {
    /// 지문을 묻지 않고 지금 금고가 열려 있는가.
    var isOpen: Bool { get }
    /// 열려 있으면 지문 없이 읽고, 잠겨 있으면 reason 으로 지문을 물어 연다.
    func open(reason: String) throws -> VaultContents
    /// 열려 있어도 reason 으로 지문을 묻고 읽는다. 항목 승인이 쓴다.
    func confirm(reason: String) throws -> VaultContents
}

/// 금고 파일과 지문 잠금(#1467)으로 여는 AgentVault.
public final class LockedVault: AgentVault {
    private let vault: VaultFile
    private let lock: VaultLock

    public init(vault: VaultFile, lock: VaultLock) {
        self.vault = vault
        self.lock = lock
    }

    public var isOpen: Bool {
        if case .unlocked = lock.state { return true }
        return false
    }

    public func open(reason: String) throws -> VaultContents {
        isOpen ? try vault.load() : try confirm(reason: reason)
    }

    public func confirm(reason: String) throws -> VaultContents {
        try lock.confirm(try vault.readHeader(), reason: reason)
        return try vault.load()
    }
}

/// 사용 기록 · 알림을 받는 자리. 실행 시작 · 끝 · 거부마다 부른다. 항목에는 값이 없다.
public protocol AgentEvents: AnyObject {
    func started(_ entry: UsageEntry)
    func finished(_ entry: UsageEntry)
    func denied(_ entry: UsageEntry)
    /// 에이전트가 항목 목록을 봤다 (#1483). 값은 없고 기록만 남긴다.
    func listed(_ entry: UsageEntry)
    /// 「원본 남음」 파일 키가 쓰인 실행이 종료 코드 0 으로 끝났다 (#1479). 앱은 이때 원본 파일을 지울지 한 번에 묻는다.
    /// command 는 실행 파일 경로다. 값은 없고 offers 는 지우기 전 대조에 쓸 금고 값을 앱 안에서만 들고 간다.
    func fileKeysWorked(_ offers: [RemainingOriginals.Offer], command: String)
}

/// 에이전트 요청 처리 (ADR-0053 「흐름」 에이전트 실행, #1468).
///
/// 순서: 명령을 실제 실행 파일로 푼다 → 금고가 열려 있으면 허용 목록을 먼저 보고 목록 밖이면 지문 없이 거부한다 →
/// 그 항목의 승인 윈도우가 없으면 지문을 묻는다(이유 문구에 항목과 명령) → 파일 키를 실행 동안만 임시 파일로 꺼내고(#1479)
/// 칸 값(파일 키는 그 경로)을 환경 변수로 넣고 인자의 자리 표시를 경로로 바꿔 실행하고 출력을 가린다 → 끝나면 임시 파일을 지운다.
/// 금고가 잠겨 있으면 허용 목록이 금고 안에 있어 먼저 볼 수 없으므로, 지문 한 번으로 금고를 열고 목록을 본 뒤 그 항목을 승인한다.
/// 파일 키 항목은 허용 목록과 함께 SSH 위임을 본다(#1483): 조회가 꺼져 있으면 거부하고, --write 는 쓰기가 켜진 동안만
/// 승인 윈도우 없이 실행마다 지문을 받는다. 쓰기 실행의 지문은 항목 승인을 열지 않는다.
/// 값을 돌려주는 경로는 없다. 응답은 종료 코드 · 거부 사유(이름만) · 가린 출력뿐이다.
public final class AgentService {
    public struct Denial: Error, Equatable {
        public enum Code: String {
            case unknownItem = "unknown-item"
            case ambiguousItem = "ambiguous-item"
            case commandNotFound = "command-not-found"
            case notAllowed = "not-allowed"
            case approvalFailed = "approval-failed"
            case missingEnvironmentName = "missing-environment-name"
            case launchFailed = "launch-failed"
            case badRequest = "bad-request"
            /// 파일 키 항목의 조회 위임이 꺼져 있다 (#1483).
            case readNotDelegated = "read-not-delegated"
            /// --write 인데 쓰기 위임이 꺼져 있거나 지났거나, 파일 키가 없는 항목이다 (#1483).
            case writeNotDelegated = "write-not-delegated"
        }

        public let code: Code
        /// 사람이 읽는 사유. 항목 이름 · 명령 · 칸 이름만 담고 값은 담지 않는다.
        public let message: String
    }

    private let vault: AgentVault
    private let approvals: ItemApprovals
    private let runner: CommandRunning
    private let events: AgentEvents
    private let keyFiles: RunKeyFiles
    /// 「원본 남음」 기억 (#1479). 성공한 실행 뒤 물을 원본을 고른다.
    private let originals: RemainingOriginals
    private let now: () -> Date

    public init(vault: AgentVault, approvals: ItemApprovals, runner: CommandRunning, events: AgentEvents,
                keyFiles: RunKeyFiles = RunKeyFiles(), originals: RemainingOriginals,
                now: @escaping () -> Date = Date.init) {
        self.vault = vault
        self.approvals = approvals
        self.runner = runner
        self.events = events
        self.keyFiles = keyFiles
        self.originals = originals
        self.now = now
    }

    /// 칸 이름 목록. 항목 승인을 받지 않는다. 금고가 잠겨 있으면 금고를 여는 지문만 묻는다.
    public func fields(_ reference: String) throws -> [AgentField] {
        let contents: VaultContents
        do {
            contents = try vault.open(reason: "에이전트가 칸 이름을 봄: \(reference)")
        } catch {
            throw Denial(code: .approvalFailed, message: "금고를 열지 못했다")
        }
        let item = try Self.find(reference, in: contents)
        return item.fields.map { AgentField(name: $0.name, environmentName: $0.effectiveEnvironmentName, isFile: $0.isFile ? true : nil) }
    }

    /// 항목 목록 (#1483). 항목 승인을 받지 않는다. 금고가 잠겨 있으면 금고를 여는 지문만 묻는다.
    /// 값은 싣지 않는다: AgentListedItem 에는 값을 담을 칸이 없다. 사용 기록에 남긴다.
    public func list(callerPID: Int32 = 0) throws -> [AgentListedItem] {
        let contents: VaultContents
        do {
            contents = try vault.open(reason: "에이전트가 항목 목록을 봄")
        } catch {
            events.denied(UsageEntry(time: now(), item: Self.allItems, command: "list", decision: .denied,
                                     reason: Denial.Code.approvalFailed.rawValue, callerPID: callerPID, action: .list))
            throw Denial(code: .approvalFailed, message: "금고를 열지 못했다")
        }
        let time = now()
        events.listed(UsageEntry(time: time, item: Self.allItems, command: "list", decision: .allowed,
                                 callerPID: callerPID, action: .list))
        return contents.sortedItems.map { AgentListedItem($0, now: time) }
    }

    /// 사용 기록에서 「항목 목록」의 항목 자리.
    static let allItems = "*"

    /// 항목으로 명령 실행. 거부면 completion 에 Denial 을 주고 nil 을 돌려준다.
    /// 실행하면 돌려준 손잡이로 끝낼 수 있다(호출자 연결이 끊겼을 때).
    @discardableResult
    public func run(_ request: AgentRunRequest, callerPID: Int32, output: @escaping (AgentOutputStream, Data) -> Void,
                    completion: @escaping (Result<Int32, Denial>) -> Void) -> CommandHandle? {
        var itemName = request.item
        var commandName = request.command.first ?? ""
        let action: UsageEntry.Action? = request.isWrite ? .write : nil
        func deny(_ denial: Denial) -> CommandHandle? {
            events.denied(UsageEntry(time: now(), item: itemName, command: commandName, decision: .denied,
                                     reason: denial.code.rawValue, callerPID: callerPID, action: action))
            completion(.failure(denial))
            return nil
        }

        guard let name = request.command.first, !name.isEmpty else {
            return deny(Denial(code: .badRequest, message: "명령이 비어 있다"))
        }
        let arguments = Array(request.command.dropFirst())
        let executable: String
        do {
            executable = try CommandResolver.resolve(name, path: request.environment["PATH"],
                                                     workingDirectory: request.workingDirectory)
        } catch {
            return deny(Denial(code: .commandNotFound, message: "명령을 찾지 못했다: \(name)"))
        }
        commandName = executable

        let item: VaultItem
        do {
            item = try authorize(request.item, executable: executable, arguments: arguments, write: request.isWrite)
        } catch let denial as Denial {
            return deny(denial)
        } catch {
            return deny(Denial(code: .approvalFailed, message: "승인받지 못했다"))
        }
        itemName = item.reference

        // 허용 목록은 위(authorize)에서 자리 표시를 바꾸기 전 인자로 대조했다. 파일 키는 여기서부터 실행이 끝날 때까지만 디스크에 있다.
        let staged: StagedKeyFiles
        do {
            staged = try keyFiles.stage(item.fields)
        } catch {
            return deny(Denial(code: .launchFailed, message: "파일 키를 임시 파일로 꺼내지 못했다"))
        }
        var handedOff = false
        defer { if !handedOff { staged.remove() } }

        let environment: [String: String]
        do {
            environment = try RunEnvironment.build(callerEnvironment: request.environment, fields: item.fields,
                                                   filePaths: staged.paths)
        } catch RunEnvironment.Failure.missingEnvironmentName(let field) {
            return deny(Denial(code: .missingEnvironmentName, message: "칸 「\(field)」의 환경 변수 이름이 없다. 앱의 등록 화면에서 키 이름을 영문으로 바꾼다"))
        } catch {
            return deny(Denial(code: .missingEnvironmentName, message: "환경 변수 이름이 없는 칸이 있다"))
        }
        let launchArguments = RunArguments.substitute(
            arguments, paths: RunEnvironment.placeholderPaths(fields: item.fields, filePaths: staged.paths))
        let secrets = item.fields.map { $0.fileContents ?? Data($0.value.utf8) }

        let launch = CommandLaunch(executable: executable, arguments: launchArguments, environment: environment,
                                   workingDirectory: request.workingDirectory, secrets: secrets)
        let started = UsageEntry(time: now(), item: itemName, command: executable, decision: .allowed, callerPID: callerPID,
                                 action: action)
        let interruption = Interruption()
        do {
            // 명령이 끝나면(실패 · 중단 포함) 종료 코드보다 먼저 임시 파일을 지운다. 중단은 실행기가 자식을 끝낸 뒤 여기로 온다.
            // 종료 코드 0 이고 중단하지 않은 실행만 「원본 남음」 파일 키가 동작한 것으로 본다(#1479). 중단된 명령이 0 으로 끝날 수도 있다.
            let handle = try runner.start(launch, output: output) { [events, now, originals] exitCode in
                staged.remove()
                events.finished(UsageEntry(time: now(), item: started.item, command: started.command, decision: .allowed,
                                           exitCode: exitCode, callerPID: callerPID, action: started.action))
                if exitCode == 0, !interruption.happened {
                    let offers = originals.offers(afterRunOf: item)
                    if !offers.isEmpty { events.fileKeysWorked(offers, command: executable) }
                }
                completion(.success(exitCode))
            }
            handedOff = true
            events.started(started)
            return InterruptibleHandle(handle, interruption: interruption)
        } catch {
            return deny(Denial(code: .launchFailed, message: "명령을 실행하지 못했다: \(executable)"))
        }
    }

    /// 허용 목록 · SSH 위임과 항목 승인. 승인되면 항목을 돌려준다.
    /// 쓰기 실행은 승인 윈도우를 보지도 열지도 않고 매번 지문을 받는다. 금고가 잠겨 있으면 그 지문 한 번이 금고도 연다.
    private func authorize(_ reference: String, executable: String, arguments: [String], write: Bool) throws -> VaultItem {
        let commandText = Self.commandText(executable, arguments)
        let reason = { (item: String) in write ? Self.writeReason(item, commandText) : Self.reason(item, commandText) }
        if vault.isOpen {
            let item = try Self.find(reference, in: try vault.open(reason: reason(reference)))
            try checkRunnable(item, executable: executable, arguments: arguments, write: write)
            if write {
                try confirm(reason: reason(item.reference))
            } else if !approvals.isApproved(item.id) {
                try confirm(reason: reason(item.reference))
                approvals.approve(item.id)
            }
            return item
        }
        let contents = try confirmAndRead(reason: reason(reference))
        let item = try Self.find(reference, in: contents)
        try checkRunnable(item, executable: executable, arguments: arguments, write: write)
        if !write { approvals.approve(item.id) }
        return item
    }

    private func checkRunnable(_ item: VaultItem, executable: String, arguments: [String], write: Bool) throws {
        try Self.checkAllowed(item, executable: executable, arguments: arguments)
        try Self.checkDelegated(item, write: write, now: now())
    }

    /// SSH 위임 대조 (#1483). 파일 키가 없는 항목은 조회에 위임을 보지 않고, 쓰기 위임은 아예 없어 --write 를 거부한다.
    static func checkDelegated(_ item: VaultItem, write: Bool, now: Date) throws {
        if write {
            guard item.hasFileKey else {
                throw Denial(code: .writeNotDelegated, message: "「\(item.reference)」에는 파일 키가 없어 쓰기 위임이 없다. --write 없이 실행한다")
            }
            guard item.delegation.writeAllowed(at: now) else {
                throw Denial(code: .writeNotDelegated, message: "「\(item.reference)」의 쓰기 위임이 꺼져 있다. 사람이 등록 화면에서 쓰기를 체크(지문)해야 한다")
            }
            return
        }
        guard !item.hasFileKey || item.delegation.read else {
            throw Denial(code: .readNotDelegated, message: "「\(item.reference)」의 조회 위임이 꺼져 있다. 사람이 등록 화면 SSH 위임에서 켠다")
        }
    }

    private func confirm(reason: String) throws {
        _ = try confirmAndRead(reason: reason)
    }

    private func confirmAndRead(reason: String) throws -> VaultContents {
        do {
            return try vault.confirm(reason: reason)
        } catch {
            throw Denial(code: .approvalFailed, message: "지문 확인을 받지 못했다")
        }
    }

    private static func checkAllowed(_ item: VaultItem, executable: String, arguments: [String]) throws {
        guard item.permits(resolvedExecutable: executable, arguments: arguments) else {
            throw Denial(code: .notAllowed, message: "「\(item.reference)」의 허용 목록에 없는 명령이다: \(executable). 앱의 등록 화면에서 허용 목록에 더한다")
        }
    }

    /// 항목 찾기: 「환경/이름」이 맞는 항목, 없으면 이름이 같은 항목이 하나뿐일 때 그 항목.
    static func find(_ reference: String, in contents: VaultContents) throws -> VaultItem {
        let byReference = contents.items.filter { $0.reference == reference }
        let candidates = byReference.isEmpty ? contents.items.filter { $0.name == reference } : byReference
        switch candidates.count {
        case 1:
            return candidates[0]
        case 0:
            throw Denial(code: .unknownItem, message: "항목이 없다: \(reference)")
        default:
            let names = candidates.map(\.reference).joined(separator: ", ")
            throw Denial(code: .ambiguousItem, message: "같은 이름의 항목이 여럿이다: \(names). 「환경/이름」으로 가리킨다")
        }
    }

    /// 지문 확인 대화상자의 이유 문구. 항목과 명령을 보인다. 너무 길면 자른다.
    static func reason(_ item: String, _ command: String) -> String {
        "에이전트 실행 승인: \(item) · \(command)"
    }

    /// 쓰기 실행의 지문 확인 이유 문구. 조회 승인과 구별되게 앞에 쓰기를 밝힌다.
    static func writeReason(_ item: String, _ command: String) -> String {
        "에이전트 쓰기 실행 승인: \(item) · \(command)"
    }

    static func commandText(_ executable: String, _ arguments: [String]) -> String {
        let text = ([executable] + arguments).joined(separator: " ")
        return text.count > commandTextLimit ? String(text.prefix(commandTextLimit)) + "…" : text
    }

    static let commandTextLimit = 120
}

/// 호출자 연결이 끊겨 실행을 끝냈는지. 끝낸 실행은 성공으로 보지 않는다.
private final class Interruption {
    private let lock = NSLock()
    private var flag = false

    var happened: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func mark() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

/// 끝낼 때 중단을 먼저 적고 실행기의 손잡이로 넘긴다.
private final class InterruptibleHandle: CommandHandle {
    private let inner: CommandHandle
    private let interruption: Interruption

    init(_ inner: CommandHandle, interruption: Interruption) {
        self.inner = inner
        self.interruption = interruption
    }

    func terminate() {
        interruption.mark()
        inner.terminate()
    }
}
