import XCTest
@testable import NookModules

/// 앱이 자기 데이터를 지우는 약속 (docs/removal-policy.md, #1565).
final class ModuleRemovalTests: XCTestCase {
    private struct Failed: Error {}
    private let suite = "nook-removal-tests"
    private let removing = ["app", ModuleRemoval.argument]

    override func tearDown() { UserDefaults.standard.removePersistentDomain(forName: suite) }

    // 평소 실행을 삭제로 읽으면 앱을 켤 때마다 금고가 지워진다.
    func test_삭제하러_띄운_것이_아니면_아무것도_지우지_않는다() {
        for arguments in [["app"], ["app", "--open"], ["app", "--open", ModuleRemoval.argument]] {
            XCTAssertNil(ModuleRemoval.run(.capture, arguments: arguments) { XCTFail("지웠다: \(arguments)") })
        }
    }

    // 실패를 성공으로 알리면 데이터가 남은 채 앱이 지워져 다시 지울 길이 없다.
    func test_지우지_못하면_실패로_끝난다() {
        XCTAssertEqual(ModuleRemoval.run(module, arguments: removing) { throw Failed() }, 1)
    }

    func test_앱의_데이터와_화면_설정을_지운다() {
        UserDefaults.standard.setPersistentDomain(["toolbar": 1], forName: suite)
        var removed = false
        XCTAssertEqual(ModuleRemoval.run(module, arguments: removing) { removed = true }, 0)
        XCTAssertTrue(removed)
        XCTAssertNil(UserDefaults.standard.persistentDomain(forName: suite))
    }

    /// 실제 앱의 설정을 건드리지 않는 시험용 모듈.
    private var module: Module {
        Module(id: "test", name: "Test", summary: "", symbol: "", bundleID: suite, executable: "", appName: "", permission: nil,
               hotKey: nil, drawsPanel: false, openTitle: nil, launchedByAgent: false, onDemand: false)
    }
}
