import XCTest
@testable import NookCore

/// 암호 생성기 (#1571).
final class GeneratorSessionTests: XCTestCase {
    // 상황: 암호를 복사해 사이트에서 바꾼 뒤, 생성기에서 조건을 건드려 새 암호가 만들어졌다. 그다음 수정 화면에 입력한다.
    // 기대: 사이트에 넣은(마지막으로 복사한) 암호와 그 규칙이 입력된다. 보이는 새 암호를 넣으면 사이트에 로그인하지 못한다.
    func test_다시_만들어도_마지막으로_복사한_암호를_입력한다() {
        var session = GeneratorSession(rule: .standard)
        XCTAssertFalse(session.asksBeforeClosing, "복사한 적이 없으면 잃을 것이 없어 묻지 않고 닫는다")
        XCTAssertEqual(session.entry, session.current)
        session.markCopied()
        let used = session.current
        session.use(PasswordRule.standard.with(length: 20))
        session.regenerate()
        XCTAssertNotEqual(session.current.password, used.password)
        XCTAssertEqual(session.entry, used)
        XCTAssertTrue(session.asksBeforeClosing)
        session.markCopied()
        XCTAssertEqual(session.entry.rule.length, 20)
    }

    // 상황: 사이트가 특정 특수문자를 거부하거나 길이를 짧게 제한해 조건을 바꾼다. 최소 개수의 합이 길이보다 커지기도 한다.
    // 기대: 바꾼 조건을 지키는 암호가 바로 나온다. 만들 수 없는 조건이면 기본 규칙으로 말없이 돌아가지 않고 맞춰 고친다.
    func test_조건을_바꾸면_그_조건을_지키는_암호가_나온다() {
        var session = GeneratorSession(rule: .standard)
        session.use(session.rule.toggling("!").toggling("#").toggling("&"))
        XCTAssertEqual(Set(session.rule.symbols), Set("@%^*-_=&"))
        for _ in 0..<200 {
            session.regenerate()
            XCTAssertFalse(session.current.password.contains { "!#".contains($0) })
        }
        session.use(session.rule.with(length: 8, uppercase: 9, lowercase: 9, digits: 9))
        XCTAssertNoThrow(try session.rule.validate())
        XCTAssertEqual(session.current.password.count, 8)

        for symbol in session.rule.symbols { session.use(session.rule.toggling(symbol)) }
        XCTAssertEqual(session.rule.minimumSymbols, 0)
        XCTAssertTrue(session.current.password.allSatisfy { $0.isLetter || $0.isNumber })
    }

    // 상황: 생성기로 만든 암호를 입력해 저장하고, 나중에 같은 필드의 암호를 다시 바꾼다. 그 사이 이름 · 메모도 고친다.
    // 기대: 필드에 통과한 규칙이 남아 있다. 금고를 다시 열어도 같다.
    func test_저장하면_통과한_규칙이_필드에_남는다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        let rule = PasswordRule.standard.with(length: 12, symbols: "-_")
        var form = RegisterForm.replacing(draft.item, in: contents)
        form.fillGenerated(fixtureValue(5), rule: rule, at: 1)
        try contents.save(try form.build())
        contents = try JSONDecoder().decode(VaultContents.self, from: JSONEncoder().encode(contents))
        var again = RegisterForm.replacing(try XCTUnwrap(contents.item(id: draft.item.id)), in: contents)
        XCTAssertEqual(again.fields[1].passwordRule, rule)
        again.memo = "메모"
        try contents.save(try again.build())
        XCTAssertEqual(contents.item(id: draft.item.id)?.fields[1].passwordRule, rule)
        XCTAssertEqual(contents.text(contents.item(id: draft.item.id), "암호"), fixtureValue(5))
    }

    // 상황: 생성기를 띄운 채 수정 화면에서 줄을 옮기거나 그 줄을 지운다. 기대: 옮긴 자리를 찾고, 지웠으면 다른 필드에 넣지 않는다.
    func test_생성기가_떠_있는_동안_줄을_옮겨도_그_필드에_입력한다() throws {
        let draft = try webItem()
        var form = RegisterForm.replacing(draft.item, in: try vaultContents(draft))
        form.moveField(at: 1, by: -1)
        XCTAssertEqual(form.textFieldIndex(named: "암호", near: 1), 0)
        form.removeField(at: 0)
        XCTAssertNil(form.textFieldIndex(named: "암호", near: 0))
    }

    func test_생성기_상태를_문자열로_바꿔도_암호가_나오지_않는다() {
        var session = GeneratorSession(rule: .standard)
        session.markCopied()
        var dumped = ""
        dump(session, to: &dumped)
        for output in ["\(session)", String(reflecting: session), dumped] { XCTAssertFalse(output.contains(session.current.password)) }
    }
}
