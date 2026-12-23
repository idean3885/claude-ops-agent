import XCTest
@testable import NookModules

/// 설치 · 제거는 launchd 작업이 하고 셸은 상태 파일로만 안다 (docs/design/nook.md 설치, #1488).
final class ModuleJobWatchTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private lazy var watch = ModuleJobWatch(ModuleRequest(.install, .capture, now: start), submittedAt: start)

    private func status(_ state: ModuleJobStatus.State, request: String? = nil, reason: String? = nil) -> ModuleJobStatus {
        ModuleJobStatus(state: state, request: request ?? watch.request.request, action: "install", module: "capture", reason: reason)
    }

    func test_작업이_끝나면_그_결과와_사유를_보인다() {
        XCTAssertEqual(watch.progress(status(.running), at: start + 5), .running)
        XCTAssertEqual(watch.progress(status(.succeeded), at: start + 5), .succeeded)
        XCTAssertEqual(watch.progress(status(.failed, reason: "bad-signature"), at: start + 5), .failed("bad-signature"))
    }

    // 상태 파일에는 이전 작업의 결과가 남아 있다. 그것을 이번 결과로 읽으면 설치하지 않았는데 끝난 것으로 보인다.
    func test_이전_요청의_결과는_이번_요청의_결과로_보지_않는다() {
        XCTAssertEqual(watch.progress(status(.succeeded, request: "2026-12-16T00:00:00Z"), at: start + 5), .running)
    }

    // 삭제는 사람이 백업을 지울지 답할 때까지 끝나지 않는다. 설치처럼 끊으면 묻는 화면이 떠 있는데 실패로 보인다 (#1565).
    func test_삭제는_사람이_답하는_동안_기다린다() {
        for action in [ModuleRequest.Action.remove, .uninstall] {
            let removal = ModuleJobWatch(ModuleRequest(action, .secrets, now: start), submittedAt: start)
            XCTAssertEqual(removal.progress(status(.running), at: start + 1799), .running)
            XCTAssertEqual(removal.progress(status(.running), at: start + 1800), .failed("no-response"))
        }
    }

    // 작업이 등록되지 않았거나 멈췄으면 상태가 바뀌지 않는다. 끝없이 「설치 중」이면 사람이 할 수 있는 일이 없다.
    func test_작업이_응답하지_않으면_실패로_본다() {
        XCTAssertEqual(watch.progress(nil, at: start + 29), .running)
        XCTAssertEqual(watch.progress(nil, at: start + 30), .failed("no-response"))
        XCTAssertEqual(watch.progress(status(.running), at: start + 60), .running)
        XCTAssertEqual(watch.progress(status(.running), at: start + 120), .failed("no-response"))
    }
}
