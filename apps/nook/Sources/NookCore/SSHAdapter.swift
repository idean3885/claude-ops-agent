import Darwin
import Foundation

/// SSH 어댑터 (ADR-0053 「도메인」 어댑터, 「결정과 근거」 어댑터별 위임, #1485).
///
/// 읽기 · 쓰기는 원격 명령 내용이 아니라 동작 이름으로 정한다. ssh 가 넘긴 원격 명령은 원격 셸이 다시 풀어,
/// 앱이 대조한 문자열과 원격에서 실행되는 명령이 같은지 확인할 수 없기 때문이다(ADR-0053 기각 사유).
///   exec -- <명령...>        읽기
///   exec-write -- <명령...>  쓰기
///   tunnel <로컬포트>:<원격호스트>:<원격포트>  읽기. 끝낼 때까지 127.0.0.1 의 로컬 포트를 원격으로 잇는다.
///
/// 값(주소 · 계정)은 ssh 설정으로 표준 입력에만 넘긴다(`-F /dev/stdin`). 파일 키는 실행 동안만 0600 임시 파일로 꺼내 `-i` 에만 쓴다.
public final class SSHAdapter: CredentialAdapter, TunnelProviding {
    public static let defaultExecutable = "/usr/bin/ssh"
    public let kind = AdapterKind.ssh

    private let runner: CommandRunning
    private let keyFiles: RunKeyFiles
    private let executable: String
    private let freePort: () throws -> Int
    private let isListening: (Int) -> Bool
    private let readyTimeout: TimeInterval

    /// freePort · isListening: 터널의 로컬 포트를 고르고 열렸는지 본다. 테스트는 가짜를 넣는다.
    public init(runner: CommandRunning, keyFiles: RunKeyFiles = RunKeyFiles(), executable: String = SSHAdapter.defaultExecutable,
                freePort: @escaping () throws -> Int = LocalPort.free, isListening: @escaping (Int) -> Bool = LocalPort.isListening,
                readyTimeout: TimeInterval = 10) {
        self.runner = runner
        self.keyFiles = keyFiles
        self.executable = executable
        self.freePort = freePort
        self.isListening = isListening
        self.readyTimeout = readyTimeout
    }

    static let hostAlias = "nook-target"

    public func access(of request: DeliveryRequest) throws -> Access {
        switch request.action {
        case "exec", "exec-write":
            _ = try Self.remoteCommand(request.arguments)
            return request.action == "exec" ? .read : .write
        case "tunnel":
            // 포트가 여는 터널(터널 너머 API)은 인자가 없다. 에이전트가 직접 여는 터널은 인자 하나다.
            if !request.arguments.isEmpty { _ = try Self.forward(request.arguments) }
            return .read
        default:
            throw AdapterRejection.unsupportedAction(request.action)
        }
    }

    public func deliver(_ request: DeliveryRequest, context: DeliveryContext, output: @escaping (AgentOutputStream, Data) -> Void,
                        completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) throws -> CommandHandle {
        let tail: [String]
        switch request.action {
        case "exec", "exec-write":
            tail = [Self.hostAlias, "--"] + (try Self.remoteCommand(request.arguments))
        case "tunnel":
            let forward = try Self.forward(request.arguments)
            tail = ["-N", "-o", "ExitOnForwardFailure=yes", "-L", "127.0.0.1:\(forward.local):\(forward.host):\(forward.port)", Self.hostAlias]
        default:
            throw AdapterRejection.unsupportedAction(request.action)
        }
        return try launch(context.fields, tail: tail, workingDirectory: context.workingDirectory, output: output) {
            completion(.success(DeliveryOutcome(exitCode: $0, accepted: $0 == 0)))
        }
    }

    public func openTunnel(fields: [ResolvedField], remoteHost: String, remotePort: Int, workingDirectory: String) throws -> OpenTunnel {
        guard VaultItem.Tunnel(viaItemID: UUID(), remoteHost: remoteHost, remotePort: remotePort).isValid else {
            throw AdapterRejection.badArguments("터널 원격 주소는 호스트:포트(1-65535) 형식이다")
        }
        let local = try freePort()
        let exited = ExitFlag()
        let handle = try launch(fields, tail: ["-N", "-o", "ExitOnForwardFailure=yes",
                                               "-L", "127.0.0.1:\(local):\(remoteHost):\(remotePort)", Self.hostAlias],
                                workingDirectory: workingDirectory, output: { _, _ in }, completion: { _ in exited.set() })
        let deadline = Date().addingTimeInterval(readyTimeout)
        while !isListening(local) {
            guard !exited.isSet, Date() < deadline else {
                handle.terminate()
                throw AdapterRejection.tunnelFailed
            }
            usleep(100_000)
        }
        return OpenTunnel(localPort: local) { handle.terminate() }
    }

    /// ssh 를 띄운다. 파일 키는 끝나면(실패 · 중단 포함) 지운다.
    private func launch(_ fields: [ResolvedField], tail: [String], workingDirectory: String,
                        output: @escaping (AgentOutputStream, Data) -> Void, completion: @escaping (Int32) -> Void) throws -> CommandHandle {
        let config = try Self.config(fields)
        let keys = fields.filter(\.isFile)
        guard keys.count == 1 else { throw keys.isEmpty ? AdapterRejection.missingField(.fileKey) : AdapterRejection.ambiguousField(.fileKey) }
        let staged: StagedKeyFiles
        do {
            staged = try keyFiles.stage(keys)
        } catch {
            throw AdapterRejection.launchFailed
        }
        guard let keyPath = staged.paths[keys[0].name] else {
            staged.remove()
            throw AdapterRejection.launchFailed
        }
        let launch = CommandLaunch(executable: executable,
                                   arguments: ["-T", "-F", "/dev/stdin", "-i", keyPath] + tail,
                                   environment: [:], workingDirectory: workingDirectory,
                                   secrets: fields.map { $0.fileContents ?? Data($0.value.utf8) },
                                   standardInput: Data(config.utf8))
        do {
            return try runner.start(launch, output: output) { code in
                staged.remove()
                completion(code)
            }
        } catch {
            staged.remove()
            throw AdapterRejection.launchFailed
        }
    }

    /// 표준 입력으로 넘길 ssh 설정. 주소(호스트 또는 호스트:포트)는 필수, 계정은 있으면 User 다.
    /// 설정 문법을 바꿀 수 있는 글자(공백 · 따옴표 · 줄바꿈 · #)가 든 값은 넣지 않고 거부한다.
    static func config(_ fields: [ResolvedField]) throws -> String {
        let context = DeliveryContext(fields: fields)
        guard let address = try context.field(.address) else { throw AdapterRejection.missingField(.address) }
        let parts = address.value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count), isSafe(parts[0]),
              parts.count == 1 || (Int(parts[1]).map { (1...65535).contains($0) } ?? false) else {
            throw AdapterRejection.unsafeValue(.address)
        }
        var lines = ["Host \(hostAlias)", "  HostName \(parts[0])"]
        if parts.count == 2 { lines.append("  Port \(parts[1])") }
        if let account = try context.field(.account) {
            guard isSafe(account.value) else { throw AdapterRejection.unsafeValue(.account) }
            lines.append("  User \(account.value)")
        }
        lines += ["  IdentitiesOnly yes", "  BatchMode yes"]
        return lines.joined(separator: "\n") + "\n"
    }

    private static func isSafe(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { safeCharacters.contains($0) }
    }

    private static let safeCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-@")

    /// exec 인자: `--` 다음의 명령 한 단어 이상.
    static func remoteCommand(_ arguments: [String]) throws -> [String] {
        guard arguments.first == "--", arguments.count >= 2, !arguments[1].isEmpty else {
            throw AdapterRejection.badArguments("exec -- <명령> [인자...] 형식이다")
        }
        return Array(arguments.dropFirst())
    }

    /// tunnel 인자: `<로컬포트>:<원격호스트>:<원격포트>` 하나.
    static func forward(_ arguments: [String]) throws -> (local: Int, host: String, port: Int) {
        let parts = arguments.count == 1 ? arguments[0].split(separator: ":", omittingEmptySubsequences: false).map(String.init) : []
        guard parts.count == 3, let local = Int(parts[0]), (1024...65535).contains(local), let port = Int(parts[2]),
              VaultItem.Tunnel(viaItemID: UUID(), remoteHost: parts[1], remotePort: port).isValid else {
            throw AdapterRejection.badArguments("tunnel <로컬포트(1024-65535)>:<원격호스트>:<원격포트> 형식이다")
        }
        return (local, parts[1], port)
    }
}

/// 자식이 끝났는지. 실행기의 completion 은 다른 큐에서 온다.
private final class ExitFlag {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

/// 터널의 로컬 포트. 127.0.0.1 에만 묶는다.
public enum LocalPort {
    /// 운영체제가 고른 빈 포트. 묶었다 바로 놓으므로 ssh 가 묶기 전에 다른 프로세스가 가져갈 수 있다(ExitOnForwardFailure 가 실패로 끝낸다).
    public static func free() throws -> Int {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { throw AdapterRejection.tunnelFailed }
        defer { close(socket) }
        var address = loopback(port: 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { throw AdapterRejection.tunnelFailed }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &length) }
        }
        guard named == 0 else { throw AdapterRejection.tunnelFailed }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    /// 127.0.0.1:port 에 연결되면 열린 것이다.
    public static func isListening(_ port: Int) -> Bool {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return false }
        defer { close(socket) }
        var address = loopback(port: UInt16(port))
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    private static func loopback(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        return address
    }
}
