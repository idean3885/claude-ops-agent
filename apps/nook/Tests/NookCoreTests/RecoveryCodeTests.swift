import XCTest
@testable import NookCore

/// 복구 코드 (ADR-0053 「도메인」 복구 코드): 앱이 만든 무작위 코드이고 사람이 보관한다.
final class RecoveryCodeTests: XCTestCase {
    // 4글자씩 하이픈으로 묶은 base32 표기를 그대로 복사해 보관한다.
    // 엔트로피가 128비트 이상이어야 느린 KDF 없이 추측을 막는다.
    func test_새_복구_코드는_160비트이고_4글자씩_묶은_base32로_보인다() throws {
        let code = try RecoveryCode.generate()
        XCTAssertEqual(code.bytes.count * 8, 160)
        let groups = code.grouped.split(separator: "-")
        XCTAssertEqual(groups.count, 8)
        XCTAssertTrue(groups.allSatisfy { $0.count == 4 })
        XCTAssertTrue(code.grouped.replacingOccurrences(of: "-", with: "").allSatisfy { "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".contains($0) })
    }

    // 같은 코드를 두 번 만들면 안 된다. 운영체제 난수에서 나온다.
    func test_만들_때마다_다른_코드가_나온다() throws {
        XCTAssertNotEqual(try RecoveryCode.generate(), try RecoveryCode.generate())
    }

    // 표기는 바이트를 그대로 옮긴 것이어야 보관한 코드로 같은 키를 다시 만든다(알려진 값으로 확인).
    func test_표기는_RFC4648_base32이고_다시_읽으면_같은_코드다() throws {
        let code = try RecoveryCode(bytes: Data(0..<20))
        XCTAssertEqual(code.grouped, "AAAQ-EAYE-AUDA-OCAJ-BIFQ-YDIO-B4IB-CEQT")
        XCTAssertEqual(try RecoveryCode(parsing: code.grouped), code)
    }

    // 복구 코드는 「복사」로 보관한 원문만 전제로 한다. 앱이 입력을 고쳐 읽으면 잘못 보관한 것을 모르고 지나간다.
    func test_보인_표기와_완전히_같지_않으면_거부한다() throws {
        let code = try RecoveryCode(bytes: Data(0..<20))
        let exact = code.grouped
        let wrong = [
            "", exact.lowercased(), exact.replacingOccurrences(of: "-", with: ""), exact.replacingOccurrences(of: "-", with: " "),
            exact.replacingOccurrences(of: "-", with: "–"), exact + "\n", " " + exact, exact + "-", String(exact.dropLast()), exact + "A",
            exact.replacingOccurrences(of: "O", with: "0"), exact.replacingOccurrences(of: "B", with: "8"), "ㅁ" + exact,
            "AAAQE-AYE-" + exact.dropFirst(10),
        ]
        for text in wrong {
            XCTAssertThrowsError(try RecoveryCode(parsing: text), text) { XCTAssertEqual($0 as? RecoveryCode.Failure, .malformed) }
        }
    }

    // 코드가 로그 · 디버그 출력에 실리지 않는다.
    func test_코드는_문자열로_바꿔도_값이_보이지_않는다() throws {
        let code = try RecoveryCode(bytes: Data(0..<20))
        for text in [String(describing: code), String(reflecting: code), "\(code)"] {
            XCTAssertFalse(text.contains(code.grouped.prefix(4)), text)
        }
    }
}
