import XCTest
@testable import NookCore

/// 칸의 환경 변수 이름과 실행 환경 (#1468).
final class EnvironmentNameTests: XCTestCase {
    // 칸 이름을 손대지 않아도 쓰이게, 영문 칸 이름은 대문자 · 밑줄로 바꾼 이름이 기본이다.
    func test_영문_칸_이름은_대문자와_밑줄로_바꾼_기본_이름을_갖는다() {
        XCTAssertEqual(EnvironmentName.defaultName(for: "api key"), "API_KEY")
        XCTAssertEqual(EnvironmentName.defaultName(for: "client-secret"), "CLIENT_SECRET")
        XCTAssertEqual(EnvironmentName.defaultName(for: "token"), "TOKEN")
        XCTAssertEqual(EnvironmentName.defaultName(for: "2fa"), "_2FA")
    }

    // 웹 로그인 종류의 한글 칸 이름은 정해 둔 기본 이름을 쓴다 (#1472).
    func test_웹_로그인_한글_칸_이름은_정해_둔_기본_이름을_쓴다() {
        XCTAssertEqual(EnvironmentName.defaultName(for: "아이디"), "USERNAME")
        XCTAssertEqual(EnvironmentName.defaultName(for: "암호"), "PASSWORD")
        XCTAssertEqual(EnvironmentName.defaultName(for: "비밀번호"), "PASSWORD")
    }

    // 그 밖의 한글 칸 이름은 바꿀 규칙이 없다. 기본 이름을 지어내지 않는다.
    func test_ASCII_가_아닌_칸_이름은_기본_이름이_없다() {
        XCTAssertNil(EnvironmentName.defaultName(for: "인증 코드"))
        XCTAssertNil(EnvironmentName.defaultName(for: "api 키"))
        XCTAssertNil(EnvironmentName.defaultName(for: "  "))
    }

    // 환경 변수 이름은 [A-Z_][A-Z0-9_]* 다. 셸 · 도구가 읽지 못하는 이름은 받지 않는다.
    func test_환경_변수_이름은_대문자_숫자_밑줄이고_숫자로_시작하지_않는다() {
        for valid in ["TOKEN", "_X", "API_KEY_2"] { XCTAssertTrue(EnvironmentName.isValid(valid), valid) }
        for invalid in ["", "token", "1X", "API-KEY", "A B", "암호"] { XCTAssertFalse(EnvironmentName.isValid(invalid), invalid) }
    }

    private func item(_ fields: [VaultItem.Field], commands: [AllowedCommand] = []) -> VaultItem {
        VaultItem(environment: "dev", name: "키", destination: .none, fields: fields, inputOrder: [], allowedCommands: commands)
    }

    private func field(_ name: String, environmentName: String? = nil) -> VaultItem.Field {
        .init(name: name, purpose: .password, valueID: UUID(), environmentName: environmentName)
    }

    private func resolved(_ name: String, _ value: String, isSecret: Bool = true, environmentName: String? = nil) -> ResolvedField {
        let stored = VaultValue.text(value, isSecret: isSecret)
        return ResolvedField(field: .init(name: name, purpose: .general, valueID: stored.id, environmentName: environmentName),
                             stored: stored)
    }

    // 사람이 고친 이름이 형식을 어기면 저장하지 않는다.
    func test_형식이_틀린_환경_변수_이름은_저장하지_않는다() {
        let bad = item([field("암호", environmentName: "pass-word")])
        XCTAssertThrowsError(try bad.validate()) { XCTAssertEqual($0 as? VaultItem.Rejection, .invalidEnvironmentName) }
    }

    // 두 칸이 같은 변수로 들어가면 한 값이 다른 값을 덮어 명령이 엉뚱한 값을 받는다.
    func test_두_칸의_환경_변수_이름이_같으면_저장하지_않는다() {
        let clash = item([field("token"), field("다른", environmentName: "TOKEN")])
        XCTAssertThrowsError(try clash.validate()) { XCTAssertEqual($0 as? VaultItem.Rejection, .duplicateEnvironmentName) }
    }

    // 허용 명령이 있으면 모든 칸 값이 들어갈 자리가 있어야 한다. 이름이 없는 칸은 실행 때 거부되므로 저장 때 알린다.
    func test_허용_명령이_있으면_모든_칸에_환경_변수_이름이_있어야_한다() {
        let commands = [AllowedCommand(executable: "/usr/bin/curl")]
        let missing = item([field("인증 코드")], commands: commands)
        XCTAssertThrowsError(try missing.validate()) { XCTAssertEqual($0 as? VaultItem.Rejection, .missingEnvironmentName) }
        XCTAssertNoThrow(try item([field("암호")]).validate())
        XCTAssertNoThrow(try item([field("암호", environmentName: "PASSWORD")], commands: commands).validate())
    }

    // 허용 목록은 실제 파일과 비교한다. 상대 경로는 어느 파일인지 정해지지 않는다.
    func test_허용_명령은_절대_경로여야_한다() {
        let relative = item([field("token")], commands: [AllowedCommand(executable: "curl")])
        XCTAssertThrowsError(try relative.validate()) { XCTAssertEqual($0 as? VaultItem.Rejection, .relativeCommandPath) }
    }

    // 명령은 호출자의 환경(PATH · HOME 등)을 그대로 받아야 평소처럼 돈다. 칸과 같은 이름의 변수는 칸 값이 이긴다.
    func test_실행_환경은_호출자_환경에_칸_값을_덮어쓴다() throws {
        let fields = [resolved("token", fixtureValue(1)), resolved("아이디", "dummy-user", isSecret: false, environmentName: "USER_ID")]
        let environment = try RunEnvironment.build(callerEnvironment: ["PATH": "/usr/bin", "TOKEN": "caller"], fields: fields)
        XCTAssertEqual(environment, ["PATH": "/usr/bin", "TOKEN": fixtureValue(1), "USER_ID": "dummy-user"])
    }

    // 이름이 없는 칸이 있으면 그 칸 값을 빼고 돌리지 않는다. 명령이 값 없이 엉뚱하게 동작한다.
    func test_환경_변수_이름이_없는_칸이_있으면_실행_환경을_만들지_않는다() {
        XCTAssertThrowsError(try RunEnvironment.build(callerEnvironment: [:], fields: [resolved("인증 코드", "")])) {
            XCTAssertEqual($0 as? RunEnvironment.Failure, .missingEnvironmentName(field: "인증 코드"))
        }
    }
}
