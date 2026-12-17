import Foundation
import NookCore

// 에이전트용 명령줄 도구 nook (docs/design/secrets.md 「흐름」 에이전트 요청 · 마지막 수단 실행, #1468 · #1485).
// 값을 받지 않는다. 앱에 XPC 로 항목 · 동작만 요청하고, 앱이 어댑터로 대상에 건네 가린 출력만 흘려보낸다.
//   nook show <항목>
//   nook connect [--auth-scheme <json>] [--body] <항목> <동작> [인자...]
//   nook list
//   nook run [--write] <항목> -- <명령> [인자...]   (마지막 수단)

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
case .show(let item):
    service.show(item) { body, denial in
        if let denial { fail("거부: \(denial)", AgentExitCode.denied) }
        guard let body, let shown = try? JSONDecoder().decode(AgentShownItem.self, from: body) else {
            fail("앱의 응답을 읽지 못했다", AgentExitCode.unavailable)
        }
        print(AgentShowing.render(shown))
        exit(0)
    }
case .connect(let item, let action, let arguments, let authScheme, let readsBody):
    // 본문은 값이 아니라 에이전트가 보낸 것 그대로다. --body 일 때만 표준 입력을 읽는다(읽지 않으면 막히지 않게).
    var body: Data?
    if readsBody {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard data.count <= AgentConnectRequest.bodyLimit else { fail("요청 본문이 1 MiB 를 넘는다", AgentExitCode.usage) }
        body = data
    }
    let request = AgentConnectRequest(item: item, action: action, arguments: arguments, authScheme: authScheme, body: body,
                                      workingDirectory: FileManager.default.currentDirectoryPath)
    guard let encoded = try? JSONEncoder().encode(request) else { fail("요청을 만들지 못했다", AgentExitCode.usage) }
    service.connect(encoded) { exitCode, denial in
        if let denial { standardError.write(Data("nook: 거부: \(denial)\n".utf8)) }
        exit(exitCode)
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
