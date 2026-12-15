import XCTest
@testable import NookCore

/// 실행기 (#1468): 실제 자식 프로세스를 띄워 가림 · 종료 코드 · 끝내기를 본다. 값은 더미 값이다.
final class ChildProcessRunnerTests: XCTestCase {
    private final class Collected {
        private let lock = NSLock()
        private var data: [AgentOutputStream: Data] = [:]

        func append(_ stream: AgentOutputStream, _ chunk: Data) {
            lock.lock(); defer { lock.unlock() }
            data[stream, default: Data()] += chunk
        }

        func text(_ stream: AgentOutputStream) -> String {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: data[stream] ?? Data(), as: UTF8.self)
        }
    }

    private func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:], secrets: [String],
                     standardInput: Data? = nil, terminateAfter: TimeInterval? = nil) throws -> (Int32, Collected) {
        let collected = Collected()
        let done = expectation(description: "종료")
        var exitCode: Int32 = -1
        let launch = CommandLaunch(executable: executable, arguments: arguments, environment: environment,
                                   workingDirectory: NSTemporaryDirectory(), secrets: secrets.map { Data($0.utf8) },
                                   standardInput: standardInput)
        let handle = try ChildProcessRunner(terminationGrace: 1).start(launch, output: collected.append) {
            exitCode = $0
            done.fulfill()
        }
        if let terminateAfter {
            DispatchQueue.global().asyncAfter(deadline: .now() + terminateAfter) { handle.terminate() }
        }
        wait(for: [done], timeout: 10)
        return (exitCode, collected)
    }

    // 명령이 값을 인자로 받아 그대로 찍어도 에이전트가 받는 출력에는 가려져 있어야 한다.
    func test_명령이_찍은_칸_값은_가려서_넘긴다() throws {
        let (code, output) = try run("/bin/echo", ["before", fixtureValue(1), "after"], secrets: [fixtureValue(1)])
        XCTAssertEqual(code, 0)
        XCTAssertEqual(output.text(.standardOutput), "before *** after\n")
    }

    // 칸 값은 환경 변수로 들어간다. 환경을 찍는 명령(printenv)이 허용돼도 출력에서는 가려진다.
    func test_환경_변수로_넣은_값을_찍어도_가린다() throws {
        let (code, output) = try run("/usr/bin/printenv", ["TOKEN"], environment: ["TOKEN": fixtureValue(2)], secrets: [fixtureValue(2)])
        XCTAssertEqual(code, 0)
        XCTAssertEqual(output.text(.standardOutput), "***\n")
    }

    // 상황: 어댑터가 값을 표준 입력으로 넘기고(#1485), 자식이 그것을 그대로 찍는다. 자식이 다 읽기 전에 끝나기도 한다.
    // 기대: 자식은 넘긴 바이트를 받고, 찍은 값은 가려지며, 읽지 않고 끝나도 앱이 SIGPIPE 로 끝나지 않는다.
    func test_표준_입력으로_넘긴_값은_자식이_받고_찍어도_가린다() throws {
        let (code, output) = try run("/bin/cat", [], secrets: [fixtureValue(3)], standardInput: Data("in \(fixtureValue(3)) out".utf8))
        XCTAssertEqual(code, 0)
        XCTAssertEqual(output.text(.standardOutput), "in *** out")
        let large = Data(repeating: 0x41, count: 1 << 20)
        XCTAssertEqual(try run("/usr/bin/true", [], secrets: [], standardInput: large).0, 0)
    }

    // 에이전트는 종료 코드로 성공 · 실패를 판단한다. 명령의 종료 코드를 그대로 돌려준다.
    func test_명령의_종료_코드를_그대로_돌려준다() throws {
        XCTAssertEqual(try run("/usr/bin/false", [], secrets: []).0, 1)
        let (code, output) = try run("/usr/bin/printenv", ["NOT_SET_VARIABLE"], secrets: [])
        XCTAssertEqual(code, 1)
        XCTAssertEqual(output.text(.standardOutput), "")
    }

    // 표준 에러도 같은 가림을 거친다.
    func test_표준_에러의_값도_가린다() throws {
        let (code, output) = try run("/bin/ls", ["/nonexistent-\(fixtureValue(3))"], secrets: [fixtureValue(3)])
        XCTAssertNotEqual(code, 0)
        XCTAssertTrue(output.text(.standardError).contains("nonexistent-***"), output.text(.standardError))
        XCTAssertFalse(output.text(.standardError).contains(fixtureValue(3)))
    }

    // 호출자 연결이 끊기면 명령을 끝낸다. 시그널로 끝난 종료 코드는 128 + 시그널 번호다.
    func test_끝내면_자식_프로세스가_끝나고_시그널_종료_코드를_준다() throws {
        let started = Date()
        let (code, _) = try run("/bin/sleep", ["30"], secrets: [], terminateAfter: 0.3)
        XCTAssertEqual(code, 128 + SIGTERM)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    // 실행 파일이 없으면 시작하지 못한다고 알린다. 조용히 성공으로 끝내지 않는다.
    func test_실행_파일이_없으면_시작하지_못한다() {
        let launch = CommandLaunch(executable: "/nonexistent/tool", arguments: [], environment: [:], workingDirectory: "/", secrets: [])
        XCTAssertThrowsError(try ChildProcessRunner().start(launch, output: { _, _ in }, completion: { _ in }))
    }
}
