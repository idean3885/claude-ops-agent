import XCTest
@testable import NookCore

/// 웹 로그인 화면의 입력란을 정하는 규칙 (#1575).
final class LoginFillTests: XCTestCase {
    private typealias Field = LoginFill.Field<String>

    private func field(_ name: String, _ kind: Field.Kind, y: CGFloat, x: CGFloat = 100, focused: Bool = false, size: CGFloat = 40) -> Field {
        Field(element: name, kind: kind, isFocused: focused, frame: CGRect(x: x, y: y, width: size * 5, height: size))
    }

    // 상황: 아이디와 비밀번호 사이에 버튼이 있는 화면에서 커서가 비밀번호 입력란에 있다.
    // 기대: 아이디까지 제자리에 넣는다. 커서부터 치면 아이디가 비밀번호 입력란에 들어간다.
    func test_커서가_비밀번호에_있어도_아이디와_비밀번호를_각자_자리에_넣는다() {
        let plan = LoginFill.plan([field("id", .text, y: 300), field("pw", .secure, y: 350, focused: true)])
        XCTAssertEqual(plan?.account, "id")
        XCTAssertEqual(plan?.password, "pw")
    }

    // 상황: 조직 · 아이디 · 비밀번호를 받는 화면이고 커서는 첫 입력란(조직)에 있다.
    // 기대: 비밀번호 바로 앞을 아이디로 본다. 조직 입력란에 넣으면 로그인하지 못한다.
    func test_입력란이_셋이면_비밀번호_바로_앞을_아이디로_본다() {
        let plan = LoginFill.plan([field("org", .text, y: 250, focused: true), field("id", .text, y: 300), field("pw", .secure, y: 350)])
        XCTAssertEqual(plan?.account, "id")
    }

    // 상황: 아이디와 비밀번호가 한 줄에 나란히 있다.
    // 기대: 왼쪽 입력란을 아이디로 본다.
    func test_한_줄에_나란히_있어도_아이디를_찾는다() {
        XCTAssertEqual(LoginFill.plan([field("id", .text, y: 300, x: 0), field("pw", .secure, y: 300, x: 400)])?.account, "id")
    }

    // 상황: 두 화면으로 나눈 로그인의 둘째 화면. 머리말에 다른 글자 입력란과 검색 입력란이 있다.
    // 기대: 비밀번호만 넣는다. 가까운 입력란이 없는데 넣으면 아이디가 엉뚱한 입력란에 들어간다.
    func test_비밀번호만_받는_화면에서는_머리말_입력란을_건드리지_않는다() {
        let plan = LoginFill.plan([field("header", .text, y: 10), field("search", .other, y: 320), field("pw", .secure, y: 400, focused: true)])
        XCTAssertNotNil(plan)
        XCTAssertNil(plan?.account)
        XCTAssertEqual(plan?.password, "pw")
    }

    // 상황: 아이디 입력란이 비밀번호와 멀리 떨어진 화면에서 아이디 입력란에 커서를 두었다.
    // 기대: 커서가 있는 입력란에 아이디를 넣는다. 비밀번호만 넣으면 사람이 가리킨 자리가 빈 채로 남는다.
    func test_아이디가_멀리_있으면_커서가_있는_입력란에_넣는다() {
        let plan = LoginFill.plan([field("id", .text, y: 10, focused: true), field("pw", .secure, y: 400)])
        XCTAssertEqual(plan?.account, "id")
        XCTAssertEqual(plan?.password, "pw")
    }

    // 상황: 두 화면으로 나눈 로그인의 첫 화면. 아이디 입력란에 커서가 있고 비밀번호 입력란은 없다.
    // 기대: 아이디만 넣는다. 비밀번호까지 치면 보이는 입력란에 비밀번호가 들어간다.
    func test_아이디를_먼저_받는_화면에서는_아이디만_넣는다() {
        let plan = LoginFill.plan([field("id", .text, y: 300, focused: true), field("language", .text, y: 600)])
        XCTAssertEqual(plan?.account, "id")
        XCTAssertNotNil(plan)
        XCTAssertNil(plan?.password)
    }

    // 상황: 비밀번호 입력란이 둘인 가입 · 비밀번호 변경 화면이거나, 비밀번호 입력란도 커서도 없는 화면이다.
    // 기대: 정하지 않고 지금처럼 타이핑한다. 짐작해서 넣으면 새 비밀번호 자리에 이전 비밀번호가 들어간다.
    func test_넣을_자리를_알_수_없으면_정하지_않는다() {
        XCTAssertNil(LoginFill.plan([field("id", .text, y: 300, focused: true), field("new", .secure, y: 350), field("again", .secure, y: 400)]))
        XCTAssertNil(LoginFill.plan([field("memo", .other, y: 300, focused: true), field("name", .text, y: 350)]))
        XCTAssertNil(LoginFill.plan([Field]()))
    }

    // 상황: 넣을 값이 오류 문구나 디버그 출력에 섞인다.
    // 기대: 아이디와 암호가 나오지 않는다. 로그에 한 번 남은 암호는 거둘 수 없다.
    func test_넣을_값을_문자열로_바꿔도_암호가_나오지_않는다() {
        let login = LoginCredentials(account: "dummy-user", password: fixtureValue(1), submits: false)
        var dumped = ""
        dump(login, to: &dumped)
        for text in ["\(login)", String(reflecting: login), dumped] {
            XCTAssertFalse(text.contains(fixtureValue(1)) || text.contains("dummy-user"))
        }
    }

    // 상황: 사람에게 보이지 않는 비밀번호 입력란을 숨겨 둔 화면이다.
    // 기대: 없는 것으로 본다. 넣으면 사람이 모르는 사이 비밀번호가 화면에 들어간다.
    func test_보이지_않는_입력란에는_넣지_않는다() {
        let plan = LoginFill.plan([field("id", .text, y: 300, focused: true), field("hidden", .secure, y: 350, size: 1)])
        XCTAssertEqual(plan?.account, "id")
        XCTAssertNotNil(plan)
        XCTAssertNil(plan?.password)
    }

    // 상황: 금고 윈도우를 연 뒤 바로 「입력」을 눌러 브라우저가 아직 입력란 정보를 내지 않았다.
    // 기대: 요청한 때부터 3초까지 기다리고, 비밀번호 입력란이 보이면 바로 끝낸다.
    func test_입력란_정보가_늦으면_기다렸다가_넣는다() {
        var settle = FormSettle(requestedAt: 100, now: 100.2)
        XCTAssertFalse(settle.isDone(now: 101, fieldCount: 0, hasSecure: false))
        XCTAssertFalse(settle.isDone(now: 102, fieldCount: 0, hasSecure: false))
        XCTAssertTrue(settle.isDone(now: 102.3, fieldCount: 2, hasSecure: true))
        XCTAssertTrue(settle.isDone(now: 103, fieldCount: 0, hasSecure: false))
    }

    // 상황: 화면을 읽는 도중이라 아이디 입력란만 먼저 보인다.
    // 기대: 입력란 수가 그대로일 때까지 기다린다. 바로 정하면 아이디만 넣고 끝난다.
    func test_비밀번호_입력란이_없으면_더_나오는지_본다() {
        var settle = FormSettle(requestedAt: 100, now: 101)
        XCTAssertFalse(settle.isDone(now: 101.1, fieldCount: 1, hasSecure: false))
        XCTAssertFalse(settle.isDone(now: 101.3, fieldCount: 1, hasSecure: false))
        XCTAssertTrue(settle.isDone(now: 101.4, fieldCount: 1, hasSecure: false))
    }

    // 상황: 금고 윈도우를 오래 열어 두었고 앞 화면에 입력란이 없다.
    // 기대: 0.5초만 보고 타이핑으로 넘긴다. 매번 3초를 기다리면 입력이 멈춘 것으로 보인다.
    func test_요청한_지_오래됐으면_짧게만_기다린다() {
        var settle = FormSettle(requestedAt: 100, now: 200)
        XCTAssertFalse(settle.isDone(now: 200.4, fieldCount: 0, hasSecure: false))
        XCTAssertTrue(settle.isDone(now: 200.5, fieldCount: 0, hasSecure: false))
    }
}
