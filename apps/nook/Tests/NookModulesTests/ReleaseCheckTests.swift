import XCTest
@testable import NookModules

/// 공개된 새 버전 확인 (#1525).
final class ReleaseCheckTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // 상황: 앱이 며칠씩 켜져 있다.
    // 기대: 한 시간마다 받고, 홈을 열면 10분만 지났어도 받는다. 시계가 바뀌어 마지막 확인이 미래여도 영영 멈추지 않는다.
    func test_한_시간마다_받고_홈을_열면_더_일찍_받는다() {
        XCTAssertTrue(ReleaseCheck.isDue(last: nil, now: now))
        XCTAssertFalse(ReleaseCheck.isDue(last: now.addingTimeInterval(-3_599), now: now))
        XCTAssertTrue(ReleaseCheck.isDue(last: now.addingTimeInterval(-3_600), now: now))
        XCTAssertTrue(ReleaseCheck.isDue(last: now.addingTimeInterval(60), now: now))
        XCTAssertFalse(ReleaseCheck.isDue(last: now.addingTimeInterval(-599), now: now, after: ReleaseCheck.intervalOnOpen))
        XCTAssertTrue(ReleaseCheck.isDue(last: now.addingTimeInterval(-600), now: now, after: ReleaseCheck.intervalOnOpen))
        XCTAssertTrue(ReleaseCheck.isDue(last: now, now: now, after: 0), "켤 때는 바로 본다")
        XCTAssertLessThan(ReleaseCheck.tick, ReleaseCheck.intervalOnOpen)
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

    // 상황: 최신 릴리즈 주소가 다른 곳으로 넘어간다(로그인 화면 · 다른 레포 · 번호가 아닌 태그).
    // 기대: 이 레포의 릴리즈 주소일 때만 태그로 읽는다.
    func test_이_레포의_릴리즈_주소에서만_태그를_읽는다() {
        let base = "https://github.com/idean3885/claude-ops-agent/releases/tag/"
        XCTAssertEqual(ReleaseCheck.tag(redirectedTo: URL(string: base + "v12.5.0")), "v12.5.0")
        for text in [base + "main", base + "v12.5", base + "v12.5.0/x", base + "v012.5.0", base,
                     "http://github.com/idean3885/claude-ops-agent/releases/tag/v1.0.0",
                     "https://example.com/idean3885/claude-ops-agent/releases/tag/v1.0.0",
                     "https://github.com/other/claude-ops-agent/releases/tag/v1.0.0"] {
            XCTAssertNil(ReleaseCheck.tag(redirectedTo: URL(string: text)), text)
        }
        XCTAssertNil(ReleaseCheck.tag(redirectedTo: nil))
        XCTAssertNil(ReleaseCheck.versionURL(tag: "main"))
        XCTAssertNil(PublishedRelease(tag: "main", version: AppVersion("0.1.0")!))
    }
}
