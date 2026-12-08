import XCTest
@testable import PasswordsCore

/// 대상이 기본 규칙을 거부하면 프리셋으로 만든다. 프리셋이 틀리면 거부가 다시 회전 도중에 난다 (#1458).
final class PasswordRuleTests: XCTestCase {
    private let letters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

    func test_기본_규칙은_지금까지의_생성_규칙과_같다() {
        let rule = PasswordRule.standard
        XCTAssertEqual(rule.length, 16)
        XCTAssertEqual(rule.minimumSymbols, 2)
        XCTAssertEqual(rule.symbols, "!@#%^*-_=")
        XCTAssertNoThrow(try rule.validate())
    }

    func test_프리셋의_길이와_종류별_최소_개수를_채운다() {
        let rule = PasswordRule(name: "20자", length: 20, minimumUppercase: 2, minimumLowercase: 2,
                                minimumDigits: 3, minimumSymbols: 1, symbols: "!_")
        for _ in 0..<500 {
            let value = PasswordGenerator.make(rule: rule)
            XCTAssertEqual(value.count, 20)
            XCTAssertGreaterThanOrEqual(value.filter { PasswordGenerator.uppercase.contains($0) }.count, 2)
            XCTAssertGreaterThanOrEqual(value.filter { PasswordGenerator.lowercase.contains($0) }.count, 2)
            XCTAssertGreaterThanOrEqual(value.filter { PasswordGenerator.digits.contains($0) }.count, 3)
            XCTAssertTrue(value.allSatisfy { letters.contains($0) || "!_".contains($0) })
        }
    }

    func test_특수문자가_없는_프리셋은_영문_숫자만_낸다() {
        let rule = PasswordRule(name: "영숫자", length: 12, minimumUppercase: 1, minimumLowercase: 1,
                                minimumDigits: 1, minimumSymbols: 0, symbols: "")
        for _ in 0..<500 {
            XCTAssertTrue(PasswordGenerator.make(rule: rule).allSatisfy { letters.contains($0) })
        }
        XCTAssertTrue(rule.summary.contains("특수문자 없음"))
    }

    func test_틀린_규칙을_거부한다() {
        func rule(length: Int = 16, symbols: String = "!", minimumSymbols: Int = 1, name: String = "x") -> PasswordRule {
            PasswordRule(name: name, length: length, minimumUppercase: 1, minimumLowercase: 1,
                         minimumDigits: 1, minimumSymbols: minimumSymbols, symbols: symbols)
        }
        XCTAssertThrowsError(try rule(length: 7).validate())
        XCTAssertThrowsError(try rule(length: 65).validate())
        XCTAssertThrowsError(try rule(length: 8, minimumSymbols: 6).validate())
        XCTAssertThrowsError(try rule(symbols: "", minimumSymbols: 1).validate())
        XCTAssertThrowsError(try rule(symbols: "a").validate())
        XCTAssertThrowsError(try rule(symbols: " ").validate())
        XCTAssertThrowsError(try rule(symbols: "!!").validate())
        XCTAssertThrowsError(try rule(name: " ").validate())
    }

    func test_검사를_거치지_않은_규칙은_기본_규칙으로_만든다() {
        let broken = PasswordRule(name: "x", length: 3, minimumUppercase: 1, minimumLowercase: 1,
                                  minimumDigits: 1, minimumSymbols: 1, symbols: "")
        XCTAssertEqual(PasswordGenerator.make(rule: broken).count, 16)
    }

    func test_규칙_표시_한_줄() {
        XCTAssertEqual(PasswordRule.standard.summary, "16자 · 대문자 1+ · 소문자 1+ · 숫자 1+ · 특수 2+ (!@#%^*-_=)")
    }

    func test_파일이_없으면_기본_규칙만() {
        let loaded = PasswordRules.load(from: URL(fileURLWithPath: "/nonexistent/password-rules.json"))
        XCTAssertEqual(loaded, PasswordRules.Loaded(rules: [.standard], notice: nil))
    }

    func test_파일의_규칙은_기본_뒤에_오고_틀린_것과_이름이_겹친_것은_뺀다() {
        let json = """
        [
          {"name":"20자","length":20,"minimumUppercase":1,"minimumLowercase":1,"minimumDigits":1,"minimumSymbols":1,"symbols":"!"},
          {"name":"기본","length":12,"minimumUppercase":1,"minimumLowercase":1,"minimumDigits":1,"minimumSymbols":0,"symbols":""},
          {"name":"짧음","length":4,"minimumUppercase":1,"minimumLowercase":1,"minimumDigits":1,"minimumSymbols":0,"symbols":""}
        ]
        """
        let loaded = PasswordRules.parse(Data(json.utf8))
        XCTAssertEqual(loaded.rules.map(\.name), ["기본", "20자"])
        XCTAssertEqual(loaded.rules.first, .standard)
        XCTAssertNotNil(loaded.notice)
    }

    func test_형식이_틀린_파일은_기본_규칙만_쓰고_안내한다() {
        let loaded = PasswordRules.parse(Data("{".utf8))
        XCTAssertEqual(loaded.rules, [.standard])
        XCTAssertNotNil(loaded.notice)
    }
}
