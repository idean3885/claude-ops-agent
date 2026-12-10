import XCTest
@testable import NookCore

/// 출력 가림 (ADR-0053 「결정과 근거」 출력 가림, #1468).
final class OutputMaskerTests: XCTestCase {
    private func mask(_ chunks: [String], secrets: [String]) -> String {
        var masker = OutputMasker(secrets: secrets)
        var output = Data()
        for chunk in chunks { output += masker.feed(Data(chunk.utf8)) }
        output += masker.finish()
        return String(decoding: output, as: UTF8.self)
    }

    // 명령이 값을 그대로 찍으면 가려야 에이전트 대화 · 로그에 남지 않는다.
    func test_출력의_칸_값은_가린다() {
        XCTAssertEqual(mask(["token=\(fixtureValue(1))\n"], secrets: [fixtureValue(1)]), "token=***\n")
    }

    // 출력은 파이프 조각으로 온다. 값이 조각 경계에 걸려도 가려야 한다. 한 바이트씩 와도 같다.
    func test_조각_경계에_걸친_값도_가린다() {
        let secret = fixtureValue(2)
        let line = "a \(secret) b \(secret)"
        let byteChunks = line.unicodeScalars.map { String($0) }
        XCTAssertEqual(mask(byteChunks, secrets: [secret]), "a *** b ***")
        let middle = secret.index(secret.startIndex, offsetBy: 5)
        XCTAssertEqual(mask(["x" + String(secret[..<middle]), String(secret[middle...]) + "y"], secrets: [secret]), "x***y")
    }

    // 칸이 여럿이면 어느 값이 나와도 가린다.
    func test_여러_칸의_값을_모두_가린다() {
        XCTAssertEqual(mask(["\(fixtureValue(1)) and dummy-user"], secrets: [fixtureValue(1), "dummy-user"]), "*** and ***")
    }

    // 한 값이 다른 값의 앞부분이면 긴 값을 먼저 가린다. 짧은 값만 가리면 긴 값의 꼬리가 드러난다.
    func test_겹치는_값은_긴_값을_먼저_가린다() {
        XCTAssertEqual(mask(["secret123!"], secrets: ["secret", "secret123"]), "***!")
        XCTAssertEqual(mask(["secret!"], secrets: ["secret", "secret123"]), "***!")
    }

    // 가리지 못한 끝 조각을 붙잡고만 있으면 출력이 잘린다. 끝나면 다 내보낸다.
    func test_끝나면_붙잡아_둔_바이트를_모두_내보낸다() {
        XCTAssertEqual(mask(["abc", "sec"], secrets: ["secret"]), "abcsec")
    }

    // 4바이트 미만 값도 가린다. 대신 같은 글자가 출력의 다른 자리에 있으면 그 자리도 가려진다(문서의 한계).
    func test_짧은_값도_가린다() {
        XCTAssertEqual(mask(["k=ab;"], secrets: ["ab"]), "k=***;")
    }

    // 값이 비어 있는 칸은 가릴 것이 없다. 빈 값으로 모든 자리를 가리면 출력이 망가진다.
    func test_빈_값과_값이_없을_때는_출력을_그대로_둔다() {
        XCTAssertEqual(mask(["plain output"], secrets: [""]), "plain output")
        XCTAssertEqual(mask(["plain", " output"], secrets: []), "plain output")
    }
}
