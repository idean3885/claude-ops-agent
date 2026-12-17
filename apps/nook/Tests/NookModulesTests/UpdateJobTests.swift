import XCTest
@testable import NookModules

/// 업데이트 버튼은 업데이트 작업을 깨우기만 한다 (ADR-0053 「업데이트는 launchd 작업으로 실행한다」, #1470).
final class UpdateTriggerTests: XCTestCase {
    private var folder: URL!
    private let source = "/Users/someone/.claude/plugins/cache/ops-agent/ops-agent/10.12.0/apps/nook"
    private let time = Date(timeIntervalSince1970: 1_800_000_000.75)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("nook-update-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // 업데이트 스크립트는 요청에서 시각 · 소스 경로 · 버전만 읽는다. 시각은 상태 파일이 결과를 가리키는 이름이라
    // 스크립트가 검사하는 초 단위 UTC 모양이어야 하고, 경로의 / 가 이스케이프되면 스크립트가 다른 경로를 읽는다.
    func test_원본_대조를_통과하면_요청_시각_소스_경로_버전을_트리거_파일에_쓴다() throws {
        let trigger = UpdateTrigger(url: folder.appendingPathComponent("Nook/update-request"))
        let version = try XCTUnwrap(AppVersion("0.12.0"))

        let submission = try trigger.submit(comparison: .matches, source: source, version: version, now: time)

        let written = try String(contentsOf: trigger.url, encoding: .utf8)
        XCTAssertEqual(written, #"{"requestedAt":"2027-01-15T08:00:00Z","source":"\#(source)","version":"0.12.0"}"#)
        XCTAssertEqual(submission, .requested(UpdateRequest(requestedAt: time, source: source, version: version)))
    }

    // 같은 사용자의 다른 프로그램이 요청을 바꿔 끼우지 못하게 0600 이고, 쓰는 도중의 반쪽 파일을 작업이 읽지 않게
    // 임시 파일에 쓴 뒤 이름을 바꾼다(같은 폴더에 임시 파일이 남지 않는다).
    func test_트리거_파일은_0600_이고_임시_파일을_남기지_않는다() throws {
        let trigger = UpdateTrigger(url: folder.appendingPathComponent("Nook/update-request"))
        _ = try trigger.submit(comparison: .matches, source: source, version: try XCTUnwrap(AppVersion("0.12.0")), now: time)

        let permissions = try FileManager.default.attributesOfItem(atPath: trigger.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        let names = try FileManager.default.contentsOfDirectory(atPath: trigger.url.deletingLastPathComponent().path)
        XCTAssertEqual(names, ["update-request"])
    }

    // 대조에서 걸린 소스(에이전트가 고친 설치본)는 서명되면 안 되므로 작업을 깨우지 않는다.
    func test_원본_대조에서_걸리면_트리거_파일을_쓰지_않는다() throws {
        let trigger = UpdateTrigger(url: folder.appendingPathComponent("Nook/update-request"))
        let version = try XCTUnwrap(AppVersion("0.12.0"))
        let failures: [SourceComparison] = [.contentDiffers("scripts/install.sh"), .extraLocalFile("x"), .missingLocalFile("VERSION")]

        for comparison in failures {
            XCTAssertEqual(try trigger.submit(comparison: comparison, source: source, version: version, now: time),
                           .sourceDiffers(comparison))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: trigger.url.path))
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
                            notifiedURL: folder.appendingPathComponent("update-notified"))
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

        let result = watch.poll()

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
