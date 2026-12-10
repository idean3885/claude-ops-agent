import XCTest
@testable import NookCore

/// 허용 목록 판정 (ADR-0053 「도메인」 허용 목록: 목록 밖은 거부, #1468).
final class AllowedCommandTests: XCTestCase {
    private var directory: URL!
    private var bin: String!
    private var tool: String!

    override func setUpWithError() throws {
        // realpath 로 /var → /private/var 를 미리 풀어 둔다. 비교는 실제 경로끼리 한다.
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nook-allow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directory = URL(fileURLWithPath: CommandResolver.realPath(base.path)!)
        bin = directory.appendingPathComponent("bin").path
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        tool = (bin as NSString).appendingPathComponent("tool")
        FileManager.default.createFile(atPath: tool, contents: Data("#!/bin/false\n".utf8), attributes: [.posixPermissions: 0o755])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func item(_ commands: [AllowedCommand]) -> VaultItem {
        VaultItem(environment: "dev", name: "토큰", destination: .none,
                  fields: [.init(name: "token", value: fixtureValue(1), isSecret: true)], inputOrder: [],
                  allowedCommands: commands)
    }

    // 에이전트는 명령 이름만 보낸다. 앱은 호출자의 PATH 로 실제 파일을 찾아 그 경로로 판정해야 이름만 같은 다른 파일을 막는다.
    func test_명령_이름은_호출자_PATH_의_절대_경로_디렉토리에서_찾는다() throws {
        XCTAssertEqual(try CommandResolver.resolve("tool", path: "/nonexistent:\(bin!)", workingDirectory: "/"), tool)
        XCTAssertThrowsError(try CommandResolver.resolve("tool", path: "/usr/bin", workingDirectory: "/"))
        XCTAssertThrowsError(try CommandResolver.resolve("", path: bin, workingDirectory: "/"))
    }

    // 작업 디렉토리는 에이전트가 고른다. PATH 의 상대 경로 · 빈 칸이 작업 디렉토리를 뜻하면 같은 이름 파일을 두어 허용 명령으로 바꿔칠 수 있다.
    // 상대 경로가 실제로 풀리는 자리(프로세스 작업 디렉토리)에 같은 이름 파일을 두어도 찾지 않아야 한다.
    func test_PATH_의_상대_경로_디렉토리는_찾지_않는다() throws {
        let previous = FileManager.default.currentDirectoryPath
        XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(directory.path))
        defer { FileManager.default.changeCurrentDirectoryPath(previous) }
        XCTAssertThrowsError(try CommandResolver.resolve("tool", path: "bin::.", workingDirectory: directory.path))
        XCTAssertThrowsError(try CommandResolver.resolve("tool", path: "bin", workingDirectory: directory.path))
    }

    // 실행 파일이 아니면(실행 권한 없음 · 디렉토리) 실행할 수 없으니 찾지 못한 것으로 본다.
    func test_실행_권한이_없는_파일과_디렉토리는_명령이_아니다() throws {
        let plain = (bin as NSString).appendingPathComponent("plain")
        FileManager.default.createFile(atPath: plain, contents: Data(), attributes: [.posixPermissions: 0o644])
        XCTAssertThrowsError(try CommandResolver.resolve("plain", path: bin, workingDirectory: "/"))
        XCTAssertThrowsError(try CommandResolver.resolve(bin, path: nil, workingDirectory: "/"))
    }

    // 「/」가 든 명령은 작업 디렉토리 기준 경로다. 링크를 거쳐 와도 실제 파일 경로로 판정한다.
    func test_경로로_준_명령과_심볼릭_링크는_실제_파일로_푼다() throws {
        let link = directory.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: tool)
        XCTAssertEqual(try CommandResolver.resolve("./link", path: nil, workingDirectory: directory.path), tool)
        XCTAssertEqual(try CommandResolver.resolve(link, path: nil, workingDirectory: "/"), tool)
        XCTAssertEqual(try CommandResolver.resolve("bin/tool", path: nil, workingDirectory: directory.path), tool)
    }

    // 사람은 링크 경로(예: 패키지 관리자의 bin)로 등록하기 쉽다. 같은 실제 파일이면 같은 명령으로 허용해야 한다.
    func test_링크_경로로_등록한_명령은_실제_파일로_온_요청을_허용한다() throws {
        let link = directory.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: tool)
        XCTAssertTrue(item([AllowedCommand(executable: link)]).permits(resolvedExecutable: tool, arguments: ["x"]))
    }

    // 허용 목록이 비어 있으면 아무것도 실행하지 않는다(디폴트 디나이). 이전 금고의 항목이 이 상태다.
    func test_허용_목록이_비어_있으면_모든_명령을_거부한다() {
        XCTAssertFalse(item([]).permits(resolvedExecutable: tool, arguments: []))
    }

    // 파일 키(PEM) 항목은 목록을 비워 두면 ssh 가 기본으로 허용되고, 다른 명령은 거부된다.
    // 사람이 목록을 적으면 그 목록이 기본을 대신한다(ssh 도 목록에 없으면 거부) (#1479).
    func test_파일_키_항목은_목록이_비면_ssh_가_기본이고_적으면_대신한다() {
        var pem = item([])
        pem.fields = [.file(name: "pem", contents: Data("dummy".utf8), fileName: "dummy.pem")]
        XCTAssertTrue(pem.permits(resolvedExecutable: "/usr/bin/ssh", arguments: ["host"]))
        XCTAssertFalse(pem.permits(resolvedExecutable: tool, arguments: []))
        pem.allowedCommands = [AllowedCommand(executable: tool)]
        XCTAssertTrue(pem.permits(resolvedExecutable: tool, arguments: []))
        XCTAssertFalse(pem.permits(resolvedExecutable: "/usr/bin/ssh", arguments: ["host"]))
        XCTAssertFalse(item([]).permits(resolvedExecutable: "/usr/bin/ssh", arguments: ["host"]))
    }

    // 목록 밖 실행 파일은 인자가 무엇이든 거부한다.
    func test_목록에_없는_실행_파일은_거부한다() {
        let other = (bin as NSString).appendingPathComponent("other")
        XCTAssertFalse(item([AllowedCommand(executable: tool)]).permits(resolvedExecutable: other, arguments: []))
    }

    // 인자 앞부분을 정하면 그 하위 명령만 허용한다. 같은 도구의 다른 하위 명령(값을 찍는 것 등)을 막는다.
    func test_인자_앞부분을_정하면_그것으로_시작하는_인자만_허용한다() {
        let allowed = item([AllowedCommand(executable: tool, argumentPrefix: ["get", "pods"])])
        XCTAssertTrue(allowed.permits(resolvedExecutable: tool, arguments: ["get", "pods", "-A"]))
        XCTAssertTrue(allowed.permits(resolvedExecutable: tool, arguments: ["get", "pods"]))
        XCTAssertFalse(allowed.permits(resolvedExecutable: tool, arguments: ["get"]))
        XCTAssertFalse(allowed.permits(resolvedExecutable: tool, arguments: ["config", "view", "get", "pods"]))
    }

    // 셸 · env 는 인자로 받은 아무 명령이나 실행하므로 등록 화면이 경고한다.
    func test_셸과_env_는_아무_명령이나_실행하는_명령으로_본다() {
        for path in ["/bin/sh", "/bin/bash", "/bin/zsh", "/usr/bin/env", "/opt/homebrew/bin/fish"] {
            XCTAssertTrue(AllowedCommand(executable: path).runsArbitraryCommands, path)
        }
        XCTAssertFalse(AllowedCommand(executable: "/usr/bin/curl").runsArbitraryCommands)
    }

    // 링크 이름이 셸이 아니어도 실제 파일이 셸이면 같은 위험이다.
    func test_셸을_가리키는_링크도_경고한다() throws {
        let link = directory.appendingPathComponent("innocent").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/bin/zsh")
        XCTAssertTrue(AllowedCommand(executable: link).runsArbitraryCommands)
    }
}
