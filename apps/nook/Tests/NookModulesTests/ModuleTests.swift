import XCTest
@testable import NookModules

/// 사람이 손에 익힌 단축키와 이어받은 식별자는 바뀌어도 컴파일에 신호가 없다 (#1488).
final class ModuleTests: XCTestCase {
    func test_캡처는_fn_F1_Secrets_는_제어_옵션_명령_L_이다() throws {
        let capture = try XCTUnwrap(Module.capture.hotKey), secrets = try XCTUnwrap(Module.secrets.hotKey)
        XCTAssertEqual(capture.keyCode, 0x7A, "F1")
        XCTAssertEqual([capture.control, capture.option, capture.command], [false, false, false])
        XCTAssertEqual(secrets.keyCode, 0x25, "L")
        XCTAssertEqual([secrets.control, secrets.option, secrets.command], [true, true, true])
    }

    // Secrets 가 이전 Nook 의 식별자를 쓰지 않으면 손쉬운 사용 권한이 끊긴다. 캡처와 같으면 권한이 섞인다.
    func test_Secrets_는_이전_Nook_의_식별자를_쓰고_서로_다르다() {
        XCTAssertEqual(Module.secrets.bundleID, "io.github.idean3885.nook")
        XCTAssertEqual(Set(Module.all.map(\.bundleID) + [NookPaths.shellBundleID]).count, Module.all.count + 1)
    }
}
