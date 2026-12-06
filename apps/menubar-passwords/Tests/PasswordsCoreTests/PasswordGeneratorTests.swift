import XCTest
@testable import PasswordsCore

/// 생성 규칙이 깨지면 사이트가 새 암호를 거부해 회전이 늦어진다 (#1422).
final class PasswordGeneratorTests: XCTestCase {
    private let forbidden = Set("<>&+")

    func test_16자이고_종류별_최소_개수를_채운다() {
        for _ in 0..<500 {
            let value = PasswordGenerator.make()
            XCTAssertEqual(value.count, 16)
            XCTAssertTrue(value.contains { PasswordGenerator.uppercase.contains($0) })
            XCTAssertTrue(value.contains { PasswordGenerator.lowercase.contains($0) })
            XCTAssertTrue(value.contains { PasswordGenerator.digits.contains($0) })
            XCTAssertGreaterThanOrEqual(value.filter { PasswordGenerator.symbols.contains($0) }.count, 2)
        }
    }

    // `< > & +` 를 거부하는 사이트가 있다. 정해진 특수문자 밖의 글자는 나오지 않는다.
    func test_정해진_글자_밖의_글자는_나오지_않는다() {
        // 목록을 구현 상수가 아니라 여기 적은 글자로 고정한다. 한 글자라도 더하면 받지 않는 사이트가 생길 수 있다.
        XCTAssertEqual(String(PasswordGenerator.symbols), "!@#%^*-_=")
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!@#%^*-_=")
        XCTAssertTrue(forbidden.isDisjoint(with: allowed))
        for _ in 0..<500 {
            XCTAssertTrue(PasswordGenerator.make().allSatisfy { allowed.contains($0) })
        }
    }

    // 호출마다 운영체제 난수원에서 새로 뽑는다. 같은 값이 다시 나오면 회전이 이전 암호로 돌아간다.
    func test_매번_다른_값이_나온다() {
        let values = Set((0..<200).map { _ in PasswordGenerator.make() })
        XCTAssertEqual(values.count, 200)
    }
}
