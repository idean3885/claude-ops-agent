import XCTest
@testable import PasswordsCore

/// 팝오버를 열 때 플러그인 설치본의 앱 버전과 설치된 앱 버전을 비교한다(#1389).
final class AppVersionTests: XCTestCase {
    // 문자열로 비교하면 0.1.10 이 0.1.9 보다 낮아져 새 버전을 놓친다.
    func test_자리마다_숫자로_비교한다() throws {
        let older = try XCTUnwrap(AppVersion("0.1.9"))
        let newer = try XCTUnwrap(AppVersion("0.1.10"))
        XCTAssertLessThan(older, newer)
        XCTAssertLessThan(try XCTUnwrap(AppVersion("0.9.9")), try XCTUnwrap(AppVersion("0.10.0")))
        XCTAssertLessThan(try XCTUnwrap(AppVersion("0.99.99")), try XCTUnwrap(AppVersion("1.0.0")))
    }

    func test_같은_버전은_같다() {
        XCTAssertEqual(AppVersion("0.1.1"), AppVersion("0.1.1"))
    }

    // VERSION 파일은 줄바꿈으로 끝난다.
    func test_끝_줄바꿈은_떼고_읽는다() {
        XCTAssertEqual(AppVersion("0.1.2\n"), AppVersion("0.1.2"))
    }

    func test_X_Y_Z가_아니면_비교할_수_없다() {
        for text in ["", "0.1", "0.1.1.1", "0.1.x", "v0.1.1", "0.1.1-rc.1", "0..1", "01.1.1", "0.1.-1", "0.1. 1"] {
            XCTAssertNil(AppVersion(text), text)
        }
    }
}

/// 설치본이 더 높으면 버전 줄이 업데이트 버튼이 되고, 같거나 낮으면 지금처럼 버전만 보인다.
final class AppUpdateOfferTests: XCTestCase {
    func test_설치본이_더_높으면_업데이트를_안내한다() {
        let update = AppUpdate.offer(installed: "0.1.9", available: "0.1.10\n")
        XCTAssertEqual(update?.installed.description, "0.1.9")
        XCTAssertEqual(update?.available.description, "0.1.10")
    }

    func test_같거나_낮으면_안내하지_않는다() {
        XCTAssertNil(AppUpdate.offer(installed: "0.1.1", available: "0.1.1"))
        XCTAssertNil(AppUpdate.offer(installed: "0.2.0", available: "0.1.9"))
    }

    // 설치본에 VERSION 이 없거나 어느 쪽이든 비교할 수 없으면 안내하지 않는다.
    func test_버전을_읽지_못하면_안내하지_않는다() {
        XCTAssertNil(AppUpdate.offer(installed: "0.1.1", available: nil))
        XCTAssertNil(AppUpdate.offer(installed: nil, available: "0.2.0"))
        XCTAssertNil(AppUpdate.offer(installed: "-", available: "0.2.0"))
        XCTAssertNil(AppUpdate.offer(installed: "0.1.1", available: "0.2"))
    }
}

/// 업데이트 명령은 심볼릭 링크를 푼 앱 소스가 플러그인 캐시 아래일 때만 실행한다.
final class PluginSourceTests: XCTestCase {
    private let cache = "/Users/someone/.claude/plugins/cache"

    func test_플러그인_캐시_아래면_실행한다() {
        XCTAssertTrue(PluginSource.isInside(
            resolvedPath: "/Users/someone/.claude/plugins/cache/ops-agent/ops-agent/10.1.0/apps/menubar-passwords",
            cacheRoot: cache))
    }

    // 링크가 작업 사본이나 다른 자리를 가리키면 그 자리의 install.sh 를 앱이 대신 실행하게 된다.
    func test_캐시_밖이면_실행하지_않는다() {
        XCTAssertFalse(PluginSource.isInside(resolvedPath: "/Users/someone/git-project/ops-agent/apps/menubar-passwords", cacheRoot: cache))
        XCTAssertFalse(PluginSource.isInside(resolvedPath: "/Users/someone/.claude/plugins/cache-other/apps/menubar-passwords", cacheRoot: cache))
        XCTAssertFalse(PluginSource.isInside(resolvedPath: cache, cacheRoot: cache))
    }

    func test_풀리지_않은_경로는_실행하지_않는다() {
        XCTAssertFalse(PluginSource.isInside(resolvedPath: "/Users/someone/.claude/plugins/cache/../../evil", cacheRoot: cache))
        XCTAssertFalse(PluginSource.isInside(resolvedPath: "Users/someone/.claude/plugins/cache/ops-agent", cacheRoot: cache))
        XCTAssertFalse(PluginSource.isInside(resolvedPath: "/anything", cacheRoot: ""))
    }
}
