import XCTest
@testable import NookModules

/// 공개된 새 버전 확인과 업데이트 명령.
final class ReleaseCheckTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // 상황: 앱이 며칠씩 켜져 있다.
    // 기대: 하루에 한 번만 받는다. 시계가 바뀌어 마지막 확인이 미래여도 영영 멈추지 않는다.
    func test_하루에_한_번만_받는다() {
        XCTAssertTrue(ReleaseCheck.isDue(last: nil, now: now))
        XCTAssertFalse(ReleaseCheck.isDue(last: now.addingTimeInterval(-86_399), now: now))
        XCTAssertTrue(ReleaseCheck.isDue(last: now.addingTimeInterval(-86_400), now: now))
        XCTAssertTrue(ReleaseCheck.isDue(last: now.addingTimeInterval(60), now: now))
    }

    // 상황: 버전 파일 대신 로그인 안내 같은 다른 내용이 온다(공용 와이파이).
    // 기대: 버전으로 읽지 않는다.
    func test_버전_번호가_아닌_응답은_버린다() {
        XCTAssertEqual(ReleaseCheck.parse(Data("0.28.0\n".utf8))?.description, "0.28.0")
        XCTAssertNil(ReleaseCheck.parse(Data("<html>로그인</html>".utf8)))
        XCTAssertNil(ReleaseCheck.parse(Data(("0.28.0" + String(repeating: "\n", count: 100)).utf8)))
        XCTAssertNil(ReleaseCheck.parse(Data()))
    }

    // 상황: 로컬에서 고친 앱을 릴리즈 전에 설치해 쓰고 있다. 버전은 마지막 릴리즈 그대로다.
    // 기대: 릴리즈 전에는 안내가 없고, 릴리즈되면 안내된다.
    func test_릴리즈_전_로컬_설치본은_릴리즈되면_안내된다() {
        XCTAssertNil(AppUpdate.offer(installed: "0.27.0", available: "0.27.0"))
        XCTAssertEqual(AppUpdate.offer(installed: "0.27.0", available: "0.28.0")?.available.description, "0.28.0")
    }

    // 상황: 레포를 받은 폴더 이름에 빈칸 · 작은따옴표가 있다.
    // 기대: 명령이 그 폴더 하나를 가리킨다. 실제 셸로 풀어 확인한다.
    func test_명령의_경로는_빈칸과_따옴표가_있어도_하나다() throws {
        let repository = "/tmp/내 폴더/it's $HOME;x"
        let command = UpdateCommand.text(repository: repository)
        XCTAssertTrue(command.contains(" pull --ff-only && bash "))
        let shell = Process()
        let output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "git() { printf '%s\\n' \"$2\"; }; bash() { printf '%s\\n' \"$1\"; }; " + command]
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, [repository, repository + "/apps/nook/scripts/install.sh"])
    }

    // 상황: 레포 자리를 적어 둔 파일이 없거나 다른 내용이다.
    // 기대: 그 값을 쓰지 않고 새로 받는 명령을 준다.
    func test_레포_자리를_모르면_새로_받는_명령이다() {
        XCTAssertEqual(UpdateCommand.repository(recorded: "/Users/a/claude-ops-agent\n"), "/Users/a/claude-ops-agent")
        for recorded in [nil, "", "relative/path", "/a\nrm -rf x"] { XCTAssertNil(UpdateCommand.repository(recorded: recorded)) }
        XCTAssertTrue(UpdateCommand.text(repository: nil).contains("git clone https://github.com/idean3885/claude-ops-agent.git"))
    }
}
