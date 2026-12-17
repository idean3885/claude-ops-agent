import XCTest
@testable import NookModules

/// 업데이트 버튼은 업데이트 작업을 깨우기만 한다 (ADR-0053 「업데이트는 launchd 작업으로 실행한다」, #1470).
final class UpdateTriggerTests: XCTestCase {
    private var folder: URL!
    private let time = Date(timeIntervalSince1970: 1_800_000_000.75)

    private func release() throws -> PublishedRelease {
        try XCTUnwrap(PublishedRelease(tag: "v12.6.0", version: try XCTUnwrap(AppVersion("0.12.0"))))
    }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("nook-update-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // 업데이트 스크립트는 요청에서 시각 · 태그 · 버전만 읽는다. 시각은 상태 파일이 결과를 가리키는 이름이라
    // 스크립트가 검사하는 초 단위 UTC 모양이어야 한다.
    func test_요청_시각_릴리즈_태그_버전을_트리거_파일에_쓴다() throws {
        let trigger = UpdateTrigger(url: folder.appendingPathComponent("Nook/update-request"))
        let request = try XCTUnwrap(trigger.submit(try release(), installed: "0.11.0", now: time))
        XCTAssertEqual(try String(contentsOf: trigger.url, encoding: .utf8),
                       #"{"requestedAt":"2027-01-15T08:00:00Z","tag":"v12.6.0","version":"0.12.0"}"#)
        XCTAssertEqual(request.id, "2027-01-15T08:00:00Z")
    }

    // 설치된 것과 같거나 낮은 버전으로 작업을 깨우면 사람은 업데이트가 실패한 것으로 읽는다.
    func test_설치된_것보다_높지_않으면_쓰지_않는다() throws {
        let trigger = UpdateTrigger(url: folder.appendingPathComponent("Nook/update-request"))
        for installed in ["0.12.0", "0.13.0", "-", nil] {
            XCTAssertNil(try trigger.submit(try release(), installed: installed, now: time))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: trigger.url.path))
    }

    // launchd 는 파일이 바뀌는 순간 작업을 띄운다. 제자리에 덮어쓰면 작업이 반쪽 요청을 읽는다.
    // 먼저 연 쪽이 이전 내용을 그대로 읽으면 이름을 바꿔 넣은 것이다.
    func test_요청은_제자리에_덮어쓰지_않는다() throws {
        let trigger = UpdateTrigger(url: folder.appendingPathComponent("Nook/update-request"))
        _ = try trigger.submit(try release(), installed: "0.11.0", now: time)
        let before = try String(contentsOf: trigger.url, encoding: .utf8)
        let opened = try FileHandle(forReadingFrom: trigger.url)
        _ = try trigger.submit(try release(), installed: "0.11.0", now: time.addingTimeInterval(60))
        XCTAssertEqual(String(decoding: try XCTUnwrap(opened.readToEnd()), as: UTF8.self), before)
        XCTAssertNotEqual(try String(contentsOf: trigger.url, encoding: .utf8), before)
    }

    // 같은 사용자의 다른 프로그램이 요청을 바꿔 끼우지 못하게 0600 이고, 쓰는 도중의 반쪽 파일을 작업이 읽지 않게
    // 임시 파일에 쓴 뒤 이름을 바꾼다(같은 폴더에 임시 파일이 남지 않는다).
    func test_트리거_파일은_0600_이고_임시_파일을_남기지_않는다() throws {
        let trigger = UpdateTrigger(url: folder.appendingPathComponent("Nook/update-request"))
        _ = try trigger.submit(try release(), installed: "0.11.0", now: time)

        let permissions = try FileManager.default.attributesOfItem(atPath: trigger.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        let names = try FileManager.default.contentsOfDirectory(atPath: trigger.url.deletingLastPathComponent().path)
        XCTAssertEqual(names, ["update-request"])
    }
}

/// 진행은 팝오버에, 결과는 시스템 알림으로 한 번만 보인다 (#1470).
final class UpdateWatchTests: XCTestCase {
    private var folder: URL!
    private var watch: UpdateWatch!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("nook-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        watch = UpdateWatch(statusURL: folder.appendingPathComponent("update-status.json"),
                            notifiedURL: folder.appendingPathComponent("update-notified"),
                            stageURL: folder.appendingPathComponent("update-stage"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func writeStatus(_ json: String) throws {
        try Data(json.utf8).write(to: watch.statusURL)
    }

    // 업데이트 스크립트가 printf 로 쓰는 모양 그대로 읽어야 팝오버 · 알림이 결과를 보인다.
    func test_업데이트_스크립트가_쓴_실패_상태를_사유와_로그_위치까지_읽는다() throws {
        try writeStatus(#"{"at":"2027-01-15T08:01:10Z","log":"/Users/someone/Library/Logs/Nook/update.log","request":"2027-01-15T08:00:00Z","state":"failed","version":"0.12.0","exitCode":3,"reason":"install-failed"}"# + "\n")

        XCTAssertEqual(UpdateStatus.load(from: watch.statusURL),
                       UpdateStatus(state: .failed, request: "2027-01-15T08:00:00Z", at: "2027-01-15T08:01:10Z",
                                    log: "/Users/someone/Library/Logs/Nook/update.log", version: "0.12.0",
                                    exitCode: 3, reason: "install-failed"))
    }

    // 업데이트하던 맥이 꺼지면 running 이 남는다. 계속 믿으면 업데이트 버튼이 다시 나오지 않는다.
    func test_오래된_진행_중은_없던_일로_본다() throws {
        try writeStatus(#"{"at":"2027-01-15T08:00:00Z","log":"/l","request":"2027-01-15T08:00:00Z","state":"running","version":"0.12.0"}"#)
        XCTAssertEqual(watch.poll(now: Date(timeIntervalSince1970: 1_800_000_000 + 31 * 60)).progress, .none)
    }

    // 켜져 있는 앱이 결과를 끝없이 기다리면 진행 문구가 남고 버튼이 다시 나오지 않는다.
    func test_결과가_오지_않으면_기다림을_끝낸다() throws {
        let began = Date(timeIntervalSince1970: 1_800_000_000)
        func status(_ request: String, _ state: UpdateStatus.State) -> UpdateStatus { UpdateStatus(state: state, request: request, at: "", log: "") }
        let wait = UpdateWait(request: "B", since: began)
        let late = began.addingTimeInterval(60)
        XCTAssertFalse(wait.isLost(.none, now: began.addingTimeInterval(59)), "작업이 뜨는 중이다")
        XCTAssertTrue(wait.isLost(.none, now: late), "작업이 뜨지 않았거나 진행 중 표시가 낡았다")
        XCTAssertTrue(wait.isLost(.finished(status("A", .succeeded)), now: late), "이전 결과만 있다")
        XCTAssertFalse(wait.isLost(.running(status("B", .running)), now: late.addingTimeInterval(600)), "오래 걸려도 진행 중이면 기다린다")
        XCTAssertFalse(wait.isLost(.finished(status("B", .failed)), now: late), "이 요청의 결과가 왔다")
        let restarted = UpdateWait(request: nil, since: began)
        XCTAssertTrue(restarted.matches(status("B", .succeeded)))
        XCTAssertTrue(restarted.isLost(.none, now: late))
    }

    // 1분 넘게 같은 문구면 멈춘 것으로 보인다. 작업이 적은 단계를 읽고, 점은 1개부터 5개까지 되풀이한다.
    func test_지금_하는_일과_움직이는_점을_보인다() throws {
        XCTAssertNil(watch.stage)
        for stage in UpdateStage.allCases {
            try Data((stage.rawValue + "\n").utf8).write(to: folder.appendingPathComponent("update-stage"))
            XCTAssertEqual(watch.stage, stage)
        }
        XCTAssertEqual(Set(UpdateStage.allCases.map(\.text)).count, UpdateStage.allCases.count)
        try Data("모름".utf8).write(to: folder.appendingPathComponent("update-stage"))
        XCTAssertNil(watch.stage)
        let dots = (0..<7).map { ProgressDots.text(at: Date(timeIntervalSinceReferenceDate: (Double($0) + 0.5) * ProgressDots.interval)).count }
        XCTAssertEqual(dots, [1, 2, 3, 4, 5, 1, 2])
    }

    // 실패하면 사람이 할 일을 알려야 한다. 코드만 보이면 다시 눌러도 되는지 모른다.
    func test_실패_사유는_사람이_할_일로_보인다() {
        for reason in ["bad-request", "download-failed", "version-mismatch", "app-mismatch", "not-newer", "install-failed", "apps-failed", "setup-failed", "interrupted", nil] {
            let text = UpdateStatus(state: .failed, request: "r", at: "a", log: "/l", reason: reason).reasonText
            XCTAssertFalse(text.contains("-"), text)
            XCTAssertTrue(text.contains("다시 누르세요") || ["not-newer", "apps-failed", "setup-failed"].contains(reason), text)
        }
    }

    // 업데이트한 적이 없거나 상태 파일이 깨졌으면 팝오버에 아무것도 보이지 않고 알리지도 않는다.
    func test_상태_파일이_없거나_깨졌으면_진행도_알림도_없다() throws {
        XCTAssertEqual(watch.poll().progress, .none)
        try writeStatus("{\"state\":")
        let result = watch.poll()
        XCTAssertEqual(result.progress, .none)
        XCTAssertNil(result.toNotify)
    }

    // 진행 중에는 팝오버에 「업데이트 중」을 보이고, 끝나지 않은 결과는 알리지 않는다.
    func test_진행_중이면_팝오버에_보이고_알리지_않는다() throws {
        try writeStatus(#"{"at":"2027-01-15T08:00:01Z","log":"/l","request":"2027-01-15T08:00:00Z","state":"running","version":"0.12.0"}"#)

        let result = watch.poll(now: Date(timeIntervalSince1970: 1_800_000_060))

        guard case .running(let status) = result.progress else { return XCTFail("\(result.progress)") }
        XCTAssertEqual(status.request, "2027-01-15T08:00:00Z")
        XCTAssertNil(result.toNotify)
    }

    // 팝오버는 몇 초마다 상태를 읽고, 성공하면 앱이 새로 뜬다. 같은 결과를 다시 알리면 사람은 업데이트가 또 돈 것으로 읽는다.
    func test_한_결과는_앱을_다시_띄워도_한_번만_알린다() throws {
        try writeStatus(#"{"at":"2027-01-15T08:02:00Z","log":"/l","request":"2027-01-15T08:00:00Z","state":"succeeded","version":"0.12.0","exitCode":0}"#)

        XCTAssertEqual(watch.poll().toNotify?.state, .succeeded)
        XCTAssertNil(watch.poll().toNotify)
        let restarted = UpdateWatch(statusURL: watch.statusURL, notifiedURL: watch.notifiedURL)
        let result = restarted.poll()
        XCTAssertNil(result.toNotify)
        guard case .finished = result.progress else { return XCTFail("\(result.progress)") }
    }

    // 다음 요청의 결과는 이전 요청을 알렸어도 새로 알린다.
    func test_다음_요청의_결과는_새로_알린다() throws {
        try writeStatus(#"{"at":"2027-01-15T08:02:00Z","log":"/l","request":"2027-01-15T08:00:00Z","state":"succeeded","exitCode":0}"#)
        _ = watch.poll()
        try writeStatus(#"{"at":"2027-01-16T08:02:00Z","log":"/l","request":"2027-01-16T08:00:00Z","state":"failed","exitCode":1,"reason":"install-failed"}"#)

        XCTAssertEqual(watch.poll().toNotify?.request, "2027-01-16T08:00:00Z")
    }
}
