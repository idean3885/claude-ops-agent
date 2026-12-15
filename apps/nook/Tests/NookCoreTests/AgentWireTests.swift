import ObjectiveC
import XCTest
@testable import NookCore

/// 에이전트 통신 규약과 명령줄 인자 (ADR-0053 「결정과 근거」 값을 돌려주는 요청을 두지 않는다, #1468).
final class AgentWireTests: XCTestCase {
    // 앱이 받는 요청은 「항목 보기」 · 「항목으로 동작 요청」(#1485) · 「항목 목록」(#1483) · 마지막 수단 「명령 실행」 넷뿐이다.
    // 하나라도 더해지면 값을 돌려주는 길이 생길 수 있다. 항목 목록의 응답에 값이 없는 것은 SSHDelegationTests 가 본다.
    func test_XPC_요청은_보기_동작_요청_목록_마지막_수단_실행_넷뿐이다() {
        var names: [String] = []
        for required in [true, false] {
            var count: UInt32 = 0
            guard let list = protocol_copyMethodDescriptionList(NookAgentService.self, required, true, &count) else { continue }
            names += (0..<Int(count)).compactMap { list[$0].name.map(NSStringFromSelector) }
            free(list)
        }
        XCTAssertEqual(Set(names), ["run:reply:", "show:reply:", "connect:reply:", "listWithReply:"])
    }

    // 애드혹 빌드는 인증서가 없다. 요건을 만들 수 없으면 리스너를 열지 않아 아무 연결도 받지 않는다.
    func test_서명_인증서가_없으면_연결_요건을_만들지_않는다() {
        XCTAssertNil(AgentWire.signingRequirement(leafCertificate: nil))
        XCTAssertNil(AgentWire.signingRequirement(leafCertificate: Data()))
    }

    // 요건은 잎 인증서 SHA-1(대문자 16진수)을 건 것이다. 실측 3 에서 이 형식으로 같은 인증서 호출자만 붙었다.
    func test_연결_요건은_잎_인증서의_SHA1_이다() {
        XCTAssertEqual(AgentWire.signingRequirement(leafCertificate: Data("abc".utf8)),
                       "certificate leaf = H\"A9993E364706816ABA3E25717850C26C9CD0D89D\"")
    }

    // 사용법: nook run <항목> -- <명령> [인자...]. 「--」 뒤는 명령의 인자라 nook 의 옵션처럼 보이는 것도 그대로 넘긴다.
    func test_run_은_항목과_구분자_뒤의_명령을_받는다() throws {
        XCTAssertEqual(try AgentCommandLine.parse(["run", "dev/api", "--", "curl", "-H", "--", "x"]),
                       .run(item: "dev/api", command: ["curl", "-H", "--", "x"], write: false))
    }

    // 사용법: nook run --write <항목> -- <명령>. --write 는 항목 앞에만 온다. 「--」 뒤의 --write 는 명령의 인자다.
    func test_run_write_는_항목_앞의_플래그로만_받는다() throws {
        XCTAssertEqual(try AgentCommandLine.parse(["run", "--write", "prod/db", "--", "ssh", "host", "--write"]),
                       .run(item: "prod/db", command: ["ssh", "host", "--write"], write: true))
        for arguments in [["run", "--write", "--", "ssh"], ["run", "--write"], ["run", "prod/db", "--write", "--", "ssh"]] {
            XCTAssertThrowsError(try AgentCommandLine.parse(arguments), "\(arguments)")
        }
    }

    // 사용법: nook list. 인자를 받지 않는다.
    func test_list_는_인자를_받지_않는다() throws {
        XCTAssertEqual(try AgentCommandLine.parse(["list"]), .list)
        XCTAssertThrowsError(try AgentCommandLine.parse(["list", "prod"]))
    }

    // 상황: 업데이트 사이에 이전 명령줄 도구가 새 앱에 요청을 보내거나, 새 도구가 조회 요청을 보낸다.
    // 기대: write 키가 없는 요청은 조회 실행으로 읽고, 조회 요청은 write 키를 싣지 않는다. 쓰기 요청은 그대로 오간다.
    // 키가 없는 요청을 읽지 못하면 업데이트 직후 모든 실행이 끊긴다.
    func test_쓰기_플래그는_없으면_조회로_읽고_조회_요청에는_싣지_않는다() throws {
        let previous = #"{"item":"dev/api","command":["curl"],"environment":{},"workingDirectory":"/tmp"}"#
        let decoded = try JSONDecoder().decode(AgentRunRequest.self, from: Data(previous.utf8))
        XCTAssertFalse(decoded.isWrite)

        let read = AgentRunRequest(item: "dev/api", command: ["curl"], environment: [:], workingDirectory: "/tmp")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(read), as: UTF8.self).contains("write"))

        let write = AgentRunRequest(item: "prod/db", command: ["ssh"], environment: [:], workingDirectory: "/tmp", write: true)
        XCTAssertTrue(try JSONDecoder().decode(AgentRunRequest.self, from: try JSONEncoder().encode(write)).isWrite)
    }

    // 구분자가 없거나 명령이 없으면 무엇을 실행할지 모른다.
    func test_run_에_구분자나_명령이_없으면_사용법_오류다() {
        for arguments in [["run", "dev/api", "curl"], ["run", "dev/api", "--"], ["run", "--", "curl"], ["run"]] {
            XCTAssertThrowsError(try AgentCommandLine.parse(arguments), "\(arguments)")
        }
    }

    // 사용법: nook show <항목> (#1485). 기존 fields 는 show 로 대체했다.
    func test_show_는_항목_하나를_받는다() throws {
        XCTAssertEqual(try AgentCommandLine.parse(["show", "dev/api"]), .show(item: "dev/api"))
        XCTAssertThrowsError(try AgentCommandLine.parse(["show"]))
        XCTAssertThrowsError(try AgentCommandLine.parse(["show", "a", "b"]))
        XCTAssertThrowsError(try AgentCommandLine.parse(["fields", "dev/api"]))
    }

    // 사용법: nook connect [--auth-scheme <json>] [--body] <항목> <동작> [인자...] (#1485).
    // 선택은 항목 앞에만 온다. 항목 뒤는 모두 동작 · 인자라 「--」 와 옵션처럼 보이는 것도 그대로 어댑터로 간다.
    func test_connect_는_선택_뒤의_항목_동작_인자를_받는다() throws {
        XCTAssertEqual(try AgentCommandLine.parse(["connect", "dev/api", "GET", "/v1/items"]),
                       .connect(item: "dev/api", action: "GET", arguments: ["/v1/items"], authScheme: nil, readsBody: false))
        XCTAssertEqual(try AgentCommandLine.parse(["connect", "prod/bastion", "exec", "--", "ls", "--body"]),
                       .connect(item: "prod/bastion", action: "exec", arguments: ["--", "ls", "--body"], authScheme: nil, readsBody: false))
        let json = #"{"baseURL":"https://api.example.com","placements":[{"purpose":"appKey","location":"header","name":"X-App-Key"}]}"#
        XCTAssertEqual(try AgentCommandLine.parse(["connect", "--auth-scheme", json, "--body", "dev/api", "POST", "/v1/items"]),
                       .connect(item: "dev/api", action: "POST", arguments: ["/v1/items"],
                                authScheme: AuthScheme(baseURL: "https://api.example.com",
                                                       placements: [.init(purpose: .appKey, location: .header, name: "X-App-Key")]),
                                readsBody: true))
        for arguments in [["connect"], ["connect", "dev/api"], ["connect", "--auth-scheme", "{", "dev/api", "GET", "/"],
                          ["connect", "--unknown", "dev/api", "GET", "/"], ["connect", "--body", "--body", "dev/api", "GET", "/"]] {
            XCTAssertThrowsError(try AgentCommandLine.parse(arguments), "\(arguments)")
        }
    }

    // 값을 출력하는 하위 명령은 없다. 모르는 하위 명령은 사용법 오류다.
    func test_값을_출력하는_하위_명령은_없다() {
        for command in ["get", "read", "export", "env", "fields"] {
            XCTAssertThrowsError(try AgentCommandLine.parse([command, "dev/api"]), command)
        }
        XCTAssertEqual(try AgentCommandLine.parse([]), .help)
        XCTAssertEqual(try AgentCommandLine.parse(["--help"]), .help)
    }

    // 요청은 JSON 으로 오간다. 명령줄 도구가 만든 요청을 앱이 그대로 읽어야 한다.
    func test_실행_요청은_JSON_으로_그대로_오간다() throws {
        let request = AgentRunRequest(item: "dev/api", command: ["curl", "x"], environment: ["PATH": "/usr/bin"], workingDirectory: "/tmp")
        XCTAssertEqual(try JSONDecoder().decode(AgentRunRequest.self, from: try JSONEncoder().encode(request)), request)
    }

    // 에이전트는 거부를 종료 코드로 알아본다(SKILL.md 의 「거부(종료 코드 77)」). 값이 바뀌면 에이전트 쪽 판정이 깨진다.
    func test_거부_종료_코드는_77_이다() {
        XCTAssertEqual(AgentExitCode.denied, 77)
    }
}
