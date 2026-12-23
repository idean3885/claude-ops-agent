import XCTest
@testable import NookModules

/// 필요한 동안만 떠 있는 앱 (#1562). 끝나지 않고 남거나 둘이 뜨는 것은 화면에 드러나지 않는다.
final class OnDemandAppTests: XCTestCase {
    private var ends = 0
    private var launched: [Process] = []
    /// 띄우는 데 걸리는 시간. 뜬 것은 앱의 첫 신호로 알아 바로 오지 않는다.
    private let launchTime: TimeInterval = 0.1
    private lazy var app: OnDemandApp = {
        let app = OnDemandApp { [unowned self] arguments, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + self.launchTime) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sleep")
                process.arguments = arguments
                try? process.run()
                self.launched.append(process)
                self.app.started(process.processIdentifier)
            }
        }
        app.onEnd = { [weak self] in self?.ends += 1 }
        return app
    }()

    private var alive: Int { launched.filter(\.isRunning).count }

    override func tearDown() {
        app.keep(nil)
        wait { !self.app.isRunning }
        launched.filter(\.isRunning).forEach { $0.terminate() }
    }

    func test_필요_없어지면_끝나고_끝났다고_알린다() {
        app.keep(["30"])
        wait { self.alive == 1 }
        app.keep(nil)
        wait { !self.app.isRunning }
        XCTAssertEqual(alive, 0)
        XCTAssertEqual(ends, 1)
    }

    // 상황: 켜자마자 끄거나 주기를 바꿔, 아직 프로세스 번호를 모른다.
    // 기대: 뜬 뒤에 끝내거나 새 인자로 바꾼다. 잊으면 아무도 끝내지 않는 앱이 남는다.
    func test_뜨는_중에_필요_없어져도_남지_않는다() {
        app.keep(["30"])
        app.keep(nil)
        wait { self.launched.count == 1 && !self.app.isRunning }
        XCTAssertEqual(alive, 0)
        app.keep(["30"])
        app.keep(["31"])
        wait { self.launched.count == 3 }
        spin(0.3)
        XCTAssertEqual(launched.filter(\.isRunning).map(\.arguments), [["31"]])
    }

    // 상황: 주기를 바꿨다 · 껐다가 끝나기 전에 바로 켰다.
    // 기대: 끝난 뒤 새로 뜬다. 중간에 끝났다고 알리면 메뉴 막대의 값이 사라졌다 나타나 옆 아이콘이 밀린다.
    func test_끝내는_중에_다시_필요해지면_이어서_새로_뜬다() {
        app.keep(["30"])
        wait { self.alive == 1 }
        app.keep(["31"])
        spin(1)
        XCTAssertEqual(launched.filter(\.isRunning).map(\.arguments), [["31"]])
        app.keep(nil)
        app.keep(["31"])
        spin(1)
        XCTAssertEqual(alive, 1)
        XCTAssertEqual(ends, 0)
    }

    // 상황: 띄우자마자 스스로 끝나는 앱이다.
    // 기대: 한 번만 뜬다. 바로 다시 띄우면 끝없이 되풀이한다.
    func test_스스로_끝나면_다음에_부를_때까지_다시_띄우지_않는다() {
        app.keep(["0"])
        wait { self.ends > 0 }
        spin(0.5)
        XCTAssertEqual(ends, 1)
        XCTAssertEqual(launched.count, 1)
        app.keep(["30"])
        wait { self.alive == 1 }
        XCTAssertEqual(alive, 1)
    }

    func test_띄우지_못하면_끝난_것으로_알리고_다음에_다시_띄운다() {
        var tries = 0
        let broken = OnDemandApp { _, failed in
            tries += 1
            failed()
        }
        broken.onEnd = { [weak self] in self?.ends += 1 }
        broken.keep(["30"])
        XCTAssertFalse(broken.isRunning)
        XCTAssertEqual(ends, 1)
        broken.keep(["30"])
        XCTAssertEqual(tries, 2)
    }

    // 상황: 떴다는 신호가 제때 오지 않아 띄우지 못한 것으로 봤는데, 그 뒤에 떴다.
    // 기대: 기다림이 끝나 다음에 다시 띄울 수 있고, 늦게 뜬 것은 끝낸다. 버려 두면 아무도 끝내지 않는 앱이 남는다.
    func test_늦게_뜬_것은_남기지_않는다() throws {
        let slow = OnDemandApp(launchLimit: 0.1) { _, _ in }
        slow.onEnd = { [weak self] in self?.ends += 1 }
        slow.keep(["30"])
        XCTAssertTrue(slow.isRunning)
        wait { !slow.isRunning }
        XCTAssertEqual(ends, 1)
        slow.keep(nil)
        let late = Process()
        late.executableURL = URL(fileURLWithPath: "/bin/sleep")
        late.arguments = ["30"]
        try late.run()
        launched.append(late)
        slow.started(late.processIdentifier)
        wait { !late.isRunning && !slow.isRunning }
        XCTAssertFalse(late.isRunning)
        slow.started(late.processIdentifier)
        XCTAssertFalse(slow.isRunning, "이미 끝난 것이 보낸 늦은 신호")
    }

    // 상황: 지켜보기 전에 이미 끝난 프로세스다(Nook 이 Monitor 를 띄우고 바로 끝났다).
    func test_이미_끝난_프로세스도_끝났다고_알린다() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        var calls = 0
        let source = ProcessExit.watch(process.processIdentifier) { calls += 1 }
        wait { calls > 0 }
        spin(0.2)
        XCTAssertEqual(calls, 1)
        source.cancel()
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func wait(_ condition: () -> Bool) {
        let limit = Date().addingTimeInterval(5)
        while !condition(), Date() < limit { spin(0.02) }
    }
}
