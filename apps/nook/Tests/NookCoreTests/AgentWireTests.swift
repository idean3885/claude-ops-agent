import ObjectiveC
import XCTest
@testable import NookCore

/// 에이전트 통신 규약과 명령줄 인자 (ADR-0053 「결정과 근거」 값을 돌려주는 요청을 두지 않는다, #1468).
final class AgentWireTests: XCTestCase {
    // 앱이 받는 요청은 「항목 보기」 · 「항목으로 동작 요청」(#1485) · 「항목 목록」(#1483) 셋뿐이다.
    // 명령 실행 요청이 다시 생기면 어댑터를 거치지 않는 위임 경로가 생긴다(ADR-0059 결정 1). 하나라도 더해지면 값을 돌려주는 길이 생길 수 있다.
    func test_XPC_요청은_보기_동작_요청_목록_셋뿐이다() {
        var names: [String] = []
        for required in [true, false] {
            var count: UInt32 = 0
            guard let list = protocol_copyMethodDescriptionList(NookAgentService.self, required, true, &count) else { continue }
            names += (0..<Int(count)).compactMap { list[$0].name.map(NSStringFromSelector) }
            free(list)
        }
        XCTAssertEqual(Set(names), ["show:reply:", "connect:reply:", "listWithReply:"])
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

    // 상황: 에이전트가 Secrets 의 명령을 부른다 (ADR-0059 결정 4).
    // 기대: list · show · connect 는 nook secrets 아래에서만 받는다. 이전 최상위 명령(nook list · show · connect · run)은 사용법 오류다.
    // 이전 이름이 남으면 이름이 두 벌이 되고, run 이 남으면 어댑터를 거치지 않는 경로가 남는다.
    func test_명령은_secrets_아래에만_있고_이전_최상위_명령은_사용법_오류다() throws {
        XCTAssertEqual(try AgentCommandLine.parse(["secrets", "list"]), .list)
        XCTAssertEqual(try AgentCommandLine.parse(["secrets", "show", "dev/api"]), .show(item: "dev/api"))
        XCTAssertEqual(try AgentCommandLine.parse(["secrets", "connect", "dev/api", "GET", "/v1"]),
                       .connect(item: "dev/api", action: "GET", arguments: ["/v1"], authScheme: nil, readsBody: false))
        for arguments in [["list"], ["show", "dev/api"], ["connect", "dev/api", "GET", "/v1"], ["run", "dev/api", "--", "curl"],
                          ["secrets", "run", "dev/api", "--", "curl"], ["secrets", "run", "--write", "dev/api", "--", "ssh"],
                          ["secret", "list"], ["capture", "list"]] {
            XCTAssertThrowsError(try AgentCommandLine.parse(arguments), "\(arguments)") { XCTAssertEqual($0 as? AgentCommandLine.Failure, .usage) }
        }
    }

    // 사용법: nook secrets list. 인자를 받지 않는다.
    func test_list_는_인자를_받지_않는다() throws {
        XCTAssertThrowsError(try AgentCommandLine.parse(["secrets", "list", "prod"]))
    }

    // 사용법: nook secrets show <항목> (#1485). 기존 fields 는 show 로 대체했다.
    func test_show_는_항목_하나를_받는다() throws {
        XCTAssertThrowsError(try AgentCommandLine.parse(["secrets", "show"]))
        XCTAssertThrowsError(try AgentCommandLine.parse(["secrets", "show", "a", "b"]))
        XCTAssertThrowsError(try AgentCommandLine.parse(["secrets", "fields", "dev/api"]))
    }

    // 사용법 문자열은 새 명령만 보이고, 옵션이 항목 이름 앞에 온다는 것을 보인다. 에이전트는 사용법을 보고 명령을 만든다.
    func test_사용법은_secrets_명령과_옵션_자리를_보인다() {
        let usage = AgentCommandLine.usage
        XCTAssertTrue(usage.contains("nook secrets connect [옵션] <항목> <동작>"), usage)
        XCTAssertTrue(usage.contains("옵션은 항목 이름 앞에 둔다"), usage)
        for line in usage.split(separator: "\n") where line.contains("nook ") {
            XCTAssertTrue(line.contains("nook secrets "), String(line))
        }
        XCTAssertFalse(usage.contains("run"), usage)
    }

    // 사용법: nook secrets connect [--auth-scheme <json>] [--body] <항목> <동작> [인자...] (#1485).
    // 선택은 항목 앞에만 온다. 항목 뒤는 모두 동작 · 인자라 「--」 와 옵션처럼 보이는 것도 그대로 어댑터로 간다.
    func test_connect_는_선택_뒤의_항목_동작_인자를_받는다() throws {
        XCTAssertEqual(try AgentCommandLine.parse(["secrets", "connect", "dev/api", "GET", "/v1/items"]),
                       .connect(item: "dev/api", action: "GET", arguments: ["/v1/items"], authScheme: nil, readsBody: false))
        XCTAssertEqual(try AgentCommandLine.parse(["secrets", "connect", "prod/bastion", "exec", "--", "ls", "--body"]),
                       .connect(item: "prod/bastion", action: "exec", arguments: ["--", "ls", "--body"], authScheme: nil, readsBody: false))
        let json = #"{"baseURL":"https://api.example.com","placements":[{"purpose":"appKey","location":"header","name":"X-App-Key"}]}"#
        XCTAssertEqual(try AgentCommandLine.parse(["secrets", "connect", "--auth-scheme", json, "--body", "dev/api", "POST", "/v1/items"]),
                       .connect(item: "dev/api", action: "POST", arguments: ["/v1/items"],
                                authScheme: AuthScheme(baseURL: "https://api.example.com",
                                                       placements: [.init(purpose: .appKey, location: .header, name: "X-App-Key")]),
                                readsBody: true))
        for arguments in [["secrets", "connect"], ["secrets", "connect", "dev/api"], ["secrets", "connect", "--auth-scheme", "{", "dev/api", "GET", "/"],
                          ["secrets", "connect", "--unknown", "dev/api", "GET", "/"], ["secrets", "connect", "--body", "--body", "dev/api", "GET", "/"]] {
            XCTAssertThrowsError(try AgentCommandLine.parse(arguments), "\(arguments)")
        }
    }

    // 값을 출력하는 하위 명령은 없다. 모르는 하위 명령은 사용법 오류다.
    func test_값을_출력하는_하위_명령은_없다() {
        for command in ["get", "read", "export", "env", "fields"] {
            XCTAssertThrowsError(try AgentCommandLine.parse([command, "dev/api"]), command)
            XCTAssertThrowsError(try AgentCommandLine.parse(["secrets", command, "dev/api"]), command)
        }
        XCTAssertEqual(try AgentCommandLine.parse([]), .help)
        XCTAssertEqual(try AgentCommandLine.parse(["--help"]), .help)
        XCTAssertEqual(try AgentCommandLine.parse(["secrets"]), .help)
    }

    // 요청은 JSON 으로 오간다. 명령줄 도구가 만든 요청을 앱이 그대로 읽어야 한다. 토큰 발급이 든 제안도 그대로 간다.
    func test_동작_요청은_JSON_으로_그대로_오간다() throws {
        let scheme = try JSONDecoder().decode(AuthScheme.self, from: Data(AgentCommandLine.tokenExample.utf8))
        let request = AgentConnectRequest(item: "dev/api", action: "GET", arguments: ["/v1"], authScheme: scheme, workingDirectory: "/tmp")
        XCTAssertEqual(try JSONDecoder().decode(AgentConnectRequest.self, from: try JSONEncoder().encode(request)), request)
        XCTAssertNotNil(request.authScheme?.token)
    }

    // 목록 출력은 필드 이름과 텍스트 · 파일 키만 보인다. 환경 변수 이름 · 인자 자리 표시는 쓰던 실행이 없어져 보이지 않는다.
    func test_목록_출력에_환경_변수_이름과_자리_표시가_없다() {
        let text = AgentListing.render([AgentListedItem(reference: "prod/server", fields: [AgentField(name: "PEM", isFile: true),
                                                                                         AgentField(name: "token")],
                                                        memo: nil, ssh: nil)])
        XCTAssertEqual(text, "prod/server\n  필드: PEM\t파일 키\n  필드: token\t텍스트")
        // 이전 앱의 응답(environmentName 이 든)도 읽는다.
        let previous = #"{"name":"PEM","environmentName":"PEM","isFile":true}"#
        XCTAssertEqual(try? JSONDecoder().decode(AgentField.self, from: Data(previous.utf8)), AgentField(name: "PEM", isFile: true))
    }

    // 에이전트는 거부를 종료 코드로 알아본다(SKILL.md 의 「거부(종료 코드 77)」). 값이 바뀌면 에이전트 쪽 판정이 깨진다.
    func test_거부_종료_코드는_77_이다() {
        XCTAssertEqual(AgentExitCode.denied, 77)
    }
}
