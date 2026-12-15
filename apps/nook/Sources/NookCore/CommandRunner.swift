import Foundation

/// 허용된 명령 한 번의 실행 내용 (#1468). 환경에 칸 값이 들어 있으므로 문자열 출력에는 실행 파일과 인자 수만 싣는다.
public struct CommandLaunch: Equatable {
    public let executable: String
    public let arguments: [String]
    public let environment: [String: String]
    public let workingDirectory: String
    /// 출력에서 가릴 값의 바이트. 텍스트 칸은 UTF-8, 파일 키는 파일 내용 그대로다 (#1479).
    public let secrets: [Data]
    /// 자식의 표준 입력으로 넘길 바이트. nil 이면 비운다(/dev/null). 어댑터는 값을 여기로만 넘긴다(ADR-0053 「결정과 근거」, #1485).
    public let standardInput: Data?

    public init(executable: String, arguments: [String], environment: [String: String], workingDirectory: String,
                secrets: [Data], standardInput: Data? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.secrets = secrets
        self.standardInput = standardInput
    }
}

extension CommandLaunch: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "CommandLaunch(executable: \(executable), arguments: \(arguments.count), environment: <masked>, standardInput: \(standardInput == nil ? "none" : "<masked>"))" }

    public var debugDescription: String { description }

    public var customMirror: Mirror { Mirror(self, children: ["launch": description]) }
}

/// 명령을 자식 프로세스로 띄우는 자리. 앱은 ChildProcessRunner 하나만 쓰고, 테스트는 가짜를 쓴다.
/// output 은 이미 가린 출력이고, completion 은 출력을 다 보낸 뒤 종료 코드로 한 번 부른다.
public protocol CommandRunning {
    func start(_ launch: CommandLaunch, output: @escaping (AgentOutputStream, Data) -> Void,
               completion: @escaping (Int32) -> Void) throws -> CommandHandle
}

/// 실행 중인 명령. 호출자 연결이 끊기면 끝낸다.
public protocol CommandHandle: AnyObject {
    func terminate()
}
