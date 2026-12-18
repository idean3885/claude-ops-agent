import Foundation

/// 사람이 등록한 프로그램 어댑터 (docs/design/secrets.md 「흐름」 어댑터 등록, #1485).
///
/// 실행 파일은 등록표의 절대 경로이고, 포트가 실행 직전에 SHA-256 고정값과 대조한다.
/// 표준 입력으로 `{"values": {용도: 값...}, "action": 동작, "args": [인자...]}` JSON 을 넘긴다. 명령 인자 · 환경 변수에는 값이 없다.
/// 파일 키 값은 내용의 base64 다. 종료 코드 75(EX_TEMPFAIL)는 「사람만 할 수 있는 사전 조건 실패」이고, 가린 출력의 첫 줄이 사유다.
/// 읽기 · 쓰기는 등록 때 정한 동작 표시를 따르고, 표시가 없으면 쓰기다.
public final class ProgramAdapter: CredentialAdapter {
    public let kind: AdapterKind
    private let registration: AdapterRegistration
    private let runner: CommandRunning

    public init(registration: AdapterRegistration, runner: CommandRunning) {
        kind = registration.kind
        self.registration = registration
        self.runner = runner
    }

    public func access(of request: DeliveryRequest) throws -> Access {
        guard !request.action.isEmpty else { throw AdapterRejection.unsupportedAction(request.action) }
        return registration.access(of: request.action)
    }

    public func deliver(_ request: DeliveryRequest, context: DeliveryContext, output: @escaping (AgentOutputStream, Data) -> Void,
                        completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) throws -> CommandHandle {
        guard case .sha256(let path, _) = registration.pin else { throw AdapterRejection.unknownAdapter(kind) }
        let launch = CommandLaunch(executable: path, arguments: [], environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
                                   workingDirectory: context.workingDirectory,
                                   // 파일 키는 JSON 에 base64 로 가므로 그 글자도 가린다.
                                   secrets: context.secrets + context.fields.filter(\.isFile).map { Data($0.value.utf8) },
                                   standardInput: try Self.input(request, fields: context.fields))
        let firstLine = FirstLine()
        do {
            return try runner.start(launch, output: { stream, data in
                firstLine.feed(stream, data)
                output(stream, data)
            }) { code in
                let precondition = code == DeliveryOutcome.preconditionExitCode ? firstLine.text : nil
                completion(.success(DeliveryOutcome(exitCode: code, accepted: code == 0, precondition: precondition)))
            }
        } catch {
            throw AdapterRejection.launchFailed
        }
    }

    /// 표준 입력 JSON. 같은 용도의 필드가 둘이면 어느 값인지 정해지지 않아 넘기지 않는다.
    static func input(_ request: DeliveryRequest, fields: [ResolvedField]) throws -> Data {
        var values: [String: String] = [:]
        for field in fields {
            guard values[field.purpose.rawValue] == nil else { throw AdapterRejection.ambiguousField(field.purpose) }
            values[field.purpose.rawValue] = field.value
        }
        let object: [String: Any] = ["values": values, "action": request.action, "args": request.arguments]
        do {
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        } catch {
            throw AdapterRejection.launchFailed
        }
    }
}

/// 가린 출력의 첫 줄(표준 에러 우선, 없으면 표준 출력). 사전 조건 실패 사유로만 쓴다.
private final class FirstLine {
    private let lock = NSLock()
    private var buffers: [AgentOutputStream: Data] = [:]

    func feed(_ stream: AgentOutputStream, _ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard (buffers[stream]?.count ?? 0) < Self.limit else { return }
        buffers[stream, default: Data()] += data.prefix(Self.limit)
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        for stream in [AgentOutputStream.standardError, .standardOutput] {
            let line = String(decoding: buffers[stream] ?? Data(), as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: true).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if !line.isEmpty { return line }
        }
        return "사전 조건을 확인한다"
    }

    private static let limit = 1024
}
