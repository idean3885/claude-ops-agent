import XCTest
@testable import PasswordsCore

/// 선택기에서 항목을 고른 뒤 타이핑 직전. 앞 앱이 그대로일 때만 값이 나간다.
final class FrontAppGuardTests: XCTestCase {
    private let own = AppIdentity(pid: 100, bundleID: "io.github.idean3885.menubar-passwords")
    private let browser = AppIdentity(pid: 200, bundleID: "com.example.browser")

    // 기억한 앱이 그대로 앞에 있으면 사람이 고른 자리에 입력해야 한다.
    func test_기억한_앱이_그대로_앞이면_타이핑한다() {
        XCTAssertTrue(FrontAppGuard.allowsTyping(remembered: browser, current: browser, own: own))
    }

    // 고르는 사이 메신저가 앞으로 오면 암호가 대화창에 들어간다.
    func test_다른_pid의_앱이_앞이면_타이핑하지_않는다() {
        let messenger = AppIdentity(pid: 300, bundleID: "com.example.browser")
        XCTAssertFalse(FrontAppGuard.allowsTyping(remembered: browser, current: messenger, own: own))
    }

    // pid 가 재사용돼 다른 앱이 같은 pid 를 받으면 번들 ID 로 갈라야 엉뚱한 앱에 들어가지 않는다.
    func test_같은_pid라도_번들이_다르면_타이핑하지_않는다() {
        let reused = AppIdentity(pid: 200, bundleID: "com.example.messenger")
        XCTAssertFalse(FrontAppGuard.allowsTyping(remembered: browser, current: reused, own: own))
    }

    // 앞 앱을 알 수 없으면 대조할 수 없다.
    func test_앞_앱을_알_수_없으면_타이핑하지_않는다() {
        XCTAssertFalse(FrontAppGuard.allowsTyping(remembered: browser, current: nil, own: own))
    }

    // 이 앱 자신(선택기 · 등록 윈도우)이 앞이면 검색 필드 · 암호 칸에 값이 찍힌다.
    func test_이_앱_자신이_앞이면_타이핑하지_않는다() {
        XCTAssertFalse(FrontAppGuard.allowsTyping(remembered: own, current: own, own: own))
        let ownOtherPid = AppIdentity(pid: 101, bundleID: own.bundleID)
        XCTAssertFalse(FrontAppGuard.allowsTyping(remembered: ownOtherPid, current: ownOtherPid, own: own))
    }
}
