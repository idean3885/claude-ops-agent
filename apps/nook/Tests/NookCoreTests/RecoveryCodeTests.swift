import XCTest
@testable import NookCore

/// 복구 코드 (ADR-0053 「도메인」 복구 코드): 앱이 만든 무작위 코드이고 사람이 종이에 적어 둔다.
final class RecoveryCodeTests: XCTestCase {
    // 코드는 사람이 옮겨 적는다. 4글자씩 하이픈으로 묶고, 헷갈리는 0 · 1 · 8 · 9 가 없는 글자만 쓴다.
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

    // 표기는 바이트를 그대로 옮긴 것이어야 종이의 코드로 같은 키를 다시 만든다(알려진 값으로 확인).
    func test_표기는_RFC4648_base32이고_다시_읽으면_같은_코드다() throws {
        let code = try RecoveryCode(bytes: Data(0..<20))
        XCTAssertEqual(code.grouped, "AAAQ-EAYE-AUDA-OCAJ-BIFQ-YDIO-B4IB-CEQT")
        XCTAssertEqual(try RecoveryCode(parsing: code.grouped), code)
    }

    // 사람은 소문자 · 공백 · 하이픈 없이 칠 수 있다. 글자 수가 다르거나 base32 밖 글자면 받지 않는다.
    func test_옮겨_적은_코드는_대소문자_공백을_무시하고_틀린_모양은_거부한다() throws {
        let code = try RecoveryCode.generate()
        let typed = code.grouped.lowercased().replacingOccurrences(of: "-", with: " ")
        XCTAssertEqual(try RecoveryCode(parsing: typed), code)
        for wrong in [String(code.grouped.dropLast()), code.grouped + "A", "0" + code.grouped.dropFirst()] {
            XCTAssertThrowsError(try RecoveryCode(parsing: wrong)) { XCTAssertEqual($0 as? RecoveryCode.Failure, .malformed) }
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
