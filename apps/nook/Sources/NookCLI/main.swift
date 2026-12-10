import Foundation
import NookCore

// 에이전트용 명령줄 도구 nook (ADR-0053 「흐름」 에이전트 실행, #1468).
// 값을 받지 않는다. 앱에 XPC 로 요청하고, 앱이 허용된 명령을 실행해 가린 출력만 흘려보낸다.
// 파일 키는 실행 동안만 임시 파일로 꺼내고, 인자의 {{환경변수이름}} 을 그 경로로 바꾼다(셸이 풀지 않게 작은따옴표로 감싼다).
//   nook run [--write] <항목> -- <명령> [인자...]
//   nook fields <항목>
//   nook list

let standardError = FileHandle.standardError

func fail(_ message: String, _ code: Int32) -> Never {
    standardError.write(Data("nook: \(message)\n".utf8))
    exit(code)
}

/// 앱이 보내는 가린 출력을 그대로 쓴다.
final class OutputSink: NSObject, NookAgentOutput {
    func write(_ data: Data, stream: Int) {
        let handle = AgentOutputStream(rawValue: stream) == .standardError ? FileHandle.standardError : FileHandle.standardOutput
        handle.write(data)
    }
}

let commandLine: AgentCommandLine
do {
    commandLine = try AgentCommandLine.parse(Array(CommandLine.arguments.dropFirst()))
} catch {
    standardError.write(Data((AgentCommandLine.usage + "\n").utf8))
    exit(AgentExitCode.usage)
}
if commandLine == .help {
    print(AgentCommandLine.usage)
    exit(0)
}

let sink = OutputSink()
let connection = NSXPCConnection(machServiceName: AgentWire.machServiceName)
connection.remoteObjectInterface = AgentWire.serviceInterface()
connection.exportedInterface = AgentWire.outputInterface()
connection.exportedObject = sink
connection.invalidationHandler = {
    fail("앱과의 연결이 끊겼다. 앱이 설치 · 실행 중인지, nook 이 앱과 같은 인증서로 서명됐는지 확인한다", AgentExitCode.unavailable)
}
connection.resume()

let service = connection.remoteObjectProxyWithErrorHandler { error in
    fail("앱에 연결하지 못했다 (오류 \((error as NSError).code))", AgentExitCode.unavailable)
} as? NookAgentService
guard let service else { fail("앱 연결 규약이 맞지 않는다", AgentExitCode.unavailable) }

switch commandLine {
case .run(let item, let command, let write):
    // 조회 실행은 write 를 싣지 않는다. 이전 앱도 그대로 읽는 요청이다.
    let request = AgentRunRequest(item: item, command: command, environment: ProcessInfo.processInfo.environment,
                                  workingDirectory: FileManager.default.currentDirectoryPath, write: write ? true : nil)
    guard let body = try? JSONEncoder().encode(request) else { fail("요청을 만들지 못했다", AgentExitCode.usage) }
    service.run(body) { exitCode, denial in
        if let denial { standardError.write(Data("nook: 거부: \(denial)\n".utf8)) }
        exit(exitCode)
    }
case .fields(let item):
    service.fields(item) { body, denial in
        if let denial { fail("거부: \(denial)", AgentExitCode.denied) }
        guard let body, let fields = try? JSONDecoder().decode([AgentField].self, from: body) else {
            fail("앱의 응답을 읽지 못했다", AgentExitCode.unavailable)
        }
        for field in fields {
            let name = field.environmentName ?? "(환경 변수 이름 없음)"
            // 파일 키는 환경 변수에 임시 파일 경로가 들어가고, 인자의 {{이름}} 도 그 경로로 바뀐다 (#1479).
            let note = field.isFile == true ? "\t파일 키: 경로, 인자에 {{\(name)}}" : ""
            print("\(field.name)\t\(name)\(note)")
        }
        exit(0)
    }
case .list:
    service.list { body, denial in
        if let denial { fail("거부: \(denial)", AgentExitCode.denied) }
        guard let body, let items = try? JSONDecoder().decode([AgentListedItem].self, from: body) else {
            fail("앱의 응답을 읽지 못했다", AgentExitCode.unavailable)
        }
        print(AgentListing.render(items))
        exit(0)
    }
case .help:
    break
}
dispatchMain()
