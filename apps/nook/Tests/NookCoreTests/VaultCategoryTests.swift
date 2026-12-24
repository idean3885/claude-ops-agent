import XCTest
@testable import NookCore

/// 상위 · 하위 카테고리 (ADR-0064, #1576).
final class VaultCategoryTests: XCTestCase {
    private func item(_ name: String, _ category: VaultCategory? = nil) -> VaultItem {
        VaultItem(environment: "", name: name, destination: .none, fields: [], inputOrder: [], categoryID: category?.id)
    }

    /// 화면에 보이는 순서 그대로. 상위는 「이름」, 하위는 「  이름」, 항목은 앞에 「-」가 붙는다.
    private func layout(_ contents: VaultContents, _ items: [VaultItem]) -> [String] {
        CategorySection.make(items, categories: contents.categories).flatMap { section in
            [section.title] + section.items.map { "- \($0.name)" }
                + section.children.flatMap { child in ["  \(child.title)"] + child.items.map { "  - \($0.name)" } }
        }
    }

    // 상황: 상위에만 넣은 항목과 하위에 넣은 항목, 카테고리 없는 항목이 섞여 있다. 이름순으로는 상위에만 넣은 항목이 하위 항목 사이에 온다.
    // 기대: 상위에만 넣은 항목이 상위 제목 바로 아래, 하위 제목보다 위다. 하위는 자기 순서대로 묶이고 카테고리 없는 항목은 맨 끝이다.
    func test_상위에만_넣은_항목은_하위_카테고리보다_위에_보인다() throws {
        var contents = VaultContents()
        let live = try contents.createCategory("서비스"), other = try contents.createCategory("다른 서비스")
        let prod = try contents.createCategory("상용", under: live.id), dev = try contents.createCategory("개발", under: live.id)
        let items = [item("메모 10"), item("콘솔", prod), item("젠킨스", live), item("가 콘솔", dev), item("API 토큰", other), item("로키", prod), item("메모 2")]
        XCTAssertEqual(layout(contents, items), ["서비스", "- 젠킨스", "  상용", "  - 로키", "  - 콘솔", "  개발", "  - 가 콘솔",
                                                 "다른 서비스", "- API 토큰", "카테고리 없음", "- 메모 2", "- 메모 10"])
        try contents.moveCategory(id: dev.id, to: 0)
        try contents.moveCategory(id: other.id, to: 0)
        XCTAssertEqual(layout(contents, items).filter { !$0.contains("-") }, ["다른 서비스", "서비스", "  개발", "  상용", "카테고리 없음"])
        XCTAssertEqual(contents.categories.path(of: prod.id), "서비스 › 상용")
        XCTAssertNil(contents.categories.path(of: nil))
    }

    // 상황: 카테고리에 항목이 없다. 기대: 목록에는 보이지 않고, 카테고리를 관리하는 화면에는 보인다. 항목은 어느 쪽에서도 빠지지 않는다.
    func test_빈_카테고리는_관리_화면에만_보인다() throws {
        var contents = VaultContents()
        let parent = try contents.createCategory("상위")
        try contents.createCategory("빈 하위", under: parent.id)
        try contents.createCategory("빈 상위")
        let items = [item("항목", parent), item("지워진 카테고리의 항목", VaultCategory(name: "없음"))]
        XCTAssertEqual(layout(contents, items), ["상위", "- 항목", "카테고리 없음", "- 지워진 카테고리의 항목"])
        let all = CategorySection.make(items, categories: contents.categories, includingEmpty: true)
        XCTAssertEqual(all.map(\.title), ["상위", "빈 상위", "카테고리 없음"])
        XCTAssertEqual(all[0].children.map(\.title), ["빈 하위"])
    }

    // 상황: 하위 카테고리 아래에 또 만들려 한다. 기대: 2단계까지만 되고 거절된다.
    func test_카테고리는_두_단계까지만_만든다() throws {
        var contents = VaultContents()
        let parent = try contents.createCategory("상위"), child = try contents.createCategory("하위", under: parent.id)
        XCTAssertThrowsError(try contents.createCategory("손자", under: child.id)) { XCTAssertEqual($0 as? VaultCategory.Rejection, .tooDeep) }
        XCTAssertThrowsError(try contents.createCategory("고아", under: UUID())) { XCTAssertEqual($0 as? VaultCategory.Rejection, .unknown) }
        XCTAssertEqual(contents.categories.count, 2)
    }

    // 상황: 같은 이름을 다시 만든다. 기대: 같은 자리에서는 만들지 않고 있는 것을 알려 준다. 다른 상위 아래에는 같은 환경 이름을 둘 수 있다.
    func test_같은_자리에는_같은_이름을_만들지_않는다() throws {
        var contents = VaultContents()
        let first = try contents.createCategory(" Google "), second = try contents.createCategory("다른 상위")
        XCTAssertEqual(first.name, "Google")
        for same in ["google", "GOOGLE  ", "Google"] {
            XCTAssertThrowsError(try contents.createCategory(same)) { XCTAssertEqual($0 as? VaultCategory.Rejection, .duplicateName(first.id)) }
            XCTAssertEqual(contents.categories.named(same, under: nil), first)
        }
        XCTAssertNoThrow(try contents.renameCategory(id: first.id, to: "google"), "대소문자만 고치는 것은 자기 자신이라 된다")
        try contents.createCategory("상용", under: first.id)
        XCTAssertNoThrow(try contents.createCategory("상용", under: second.id))
        XCTAssertThrowsError(try contents.createCategory("상용".decomposedStringWithCanonicalMapping, under: second.id))
        XCTAssertThrowsError(try contents.createCategory("  ")) { XCTAssertEqual($0 as? VaultCategory.Rejection, .emptyName) }
    }

    // 상황: 상위와 하위가 섞인 목록에서 자리를 정해 만들고, 끝을 넘겨 옮긴다. 기대: 같은 단계 안에서만 자리가 바뀌고 다른 단계의 순서는 그대로다.
    func test_순서는_같은_단계_안에서만_바뀐다() throws {
        var contents = VaultContents()
        let a = try contents.createCategory("가")
        for name in ["하나", "둘"] { try contents.createCategory(name, under: a.id) }
        try contents.createCategory("나")
        try contents.createCategory("다", at: 1)
        try contents.createCategory("셋", under: a.id, at: 0)
        XCTAssertEqual(contents.categories.under(nil).map(\.name), ["가", "다", "나"])
        XCTAssertEqual(contents.categories.under(a.id).map(\.name), ["셋", "하나", "둘"])
        try contents.moveCategory(id: a.id, to: 99)
        try contents.moveCategory(id: contents.categories.under(a.id)[2].id, to: -1)
        XCTAssertEqual(contents.categories.under(nil).map(\.name), ["다", "나", "가"])
        XCTAssertEqual(contents.categories.under(a.id).map(\.name), ["둘", "셋", "하나"])
    }

    // 상황: 개수와 이름 길이가 상한에 닿았다. 기대: 상한까지는 되고 넘는 것만 거절된다. 상위와 하위를 함께 센다.
    func test_상한을_넘는_카테고리는_만들지_못한다() throws {
        var contents = VaultContents()
        let parent = try contents.createCategory("상위")
        for number in 2...VaultCategory.totalLimit { try contents.createCategory("하위 \(number)", under: parent.id) }
        XCTAssertThrowsError(try contents.createCategory("하나 더")) { XCTAssertEqual($0 as? VaultCategory.Rejection, .tooMany) }
        XCTAssertNoThrow(try contents.renameCategory(id: parent.id, to: String(repeating: "가", count: VaultCategory.nameLimit)))
        XCTAssertThrowsError(try contents.renameCategory(id: parent.id, to: String(repeating: "가", count: VaultCategory.nameLimit + 1))) {
            XCTAssertEqual($0 as? VaultCategory.Rejection, .nameTooLong)
        }
    }

    // 상황: 항목이 든 하위를 지우고, 이어서 상위를 지운다. 그사이 열어 둔 수정 화면을 저장한다.
    // 기대: 항목은 지워지지 않는다. 하위를 지우면 상위로 올라가고, 상위를 지우면 카테고리가 없어진다. 열어 둔 수정도 저장된다.
    func test_카테고리를_지워도_항목은_남는다() throws {
        var contents = VaultContents()
        let parent = try contents.createCategory("상위")
        let removed = try contents.createCategory("지울 하위", under: parent.id), other = try contents.createCategory("다른 하위", under: parent.id)
        var first = try webItem(name: "A"), second = try webItem(name: "B")
        first.item.categoryID = removed.id
        second.item.categoryID = other.id
        try contents.save(first)
        try contents.save(second)
        let form = RegisterForm.replacing(try XCTUnwrap(contents.item(id: first.item.id)), in: contents)

        contents.deleteCategory(id: removed.id)
        XCTAssertEqual(contents.item(id: first.item.id)?.categoryID, parent.id)
        XCTAssertEqual(contents.item(id: second.item.id)?.categoryID, other.id)
        try contents.save(try form.build())
        XCTAssertNil(contents.item(id: first.item.id)?.categoryID, "없는 카테고리를 가리킨 채 저장됐다")

        contents.deleteCategory(id: parent.id)
        XCTAssertEqual(contents.categories, [])
        XCTAssertEqual(contents.items.map(\.categoryID), [nil, nil])
        XCTAssertEqual(contents.items.count, 2)
    }

    // 상황: 하위에 든 항목의 수정 화면을 열어 둔 채 설정에서 그 하위를, 이어서 상위까지 지운다.
    // 기대: 열어 둔 화면의 선택도 금고의 항목과 같이 상위로 올라가고, 상위도 없으면 비워진다. 다른 카테고리를 바꾼 것은 영향이 없다.
    func test_열어_둔_수정_화면의_선택도_금고와_같이_옮겨진다() throws {
        var contents = VaultContents()
        let parent = try contents.createCategory("상위"), child = try contents.createCategory("하위", under: parent.id), other = try contents.createCategory("다른 상위")
        let opened = contents.categories
        contents.deleteCategory(id: other.id)
        XCTAssertEqual(opened.place(of: child.id, after: contents.categories), child.id)
        contents.deleteCategory(id: child.id)
        XCTAssertEqual(opened.place(of: child.id, after: contents.categories), parent.id)
        contents.deleteCategory(id: parent.id)
        XCTAssertNil(opened.place(of: child.id, after: contents.categories))
        XCTAssertNil(opened.place(of: nil, after: opened))
    }

    // 상황: 수정 화면에서 하위 카테고리를 선택해 저장하고 상세를 연다. 기대: 「상위 › 하위」로 보인다. 카테고리가 없으면 없다.
    func test_선택한_카테고리가_저장되고_상세에_보인다() throws {
        var contents = try vaultContents(try webItem())
        let id = contents.items[0].id
        XCTAssertNil(ItemOverview.make(contents.items[0], in: contents, at: Date()).category)
        let parent = try contents.createCategory("서비스"), child = try contents.createCategory("상용", under: parent.id)
        var form = RegisterForm.replacing(contents.items[0], in: contents)
        form.categoryID = child.id
        try contents.save(try form.build())
        XCTAssertEqual(ItemOverview.make(try XCTUnwrap(contents.item(id: id)), in: contents, at: Date()).category, "서비스 › 상용")
        XCTAssertEqual(RegisterForm.replacing(contents.items[0], in: contents).categoryID, child.id)
    }

    // 상황: 묶음을 접고 앱을 다시 연다. 기대: 접은 것만 접힌 채이고, 다시 누르면 펼쳐진다. 접으면 하위까지 더한 항목 수를 보인다. 저장하는 글자에 이름은 없다.
    func test_접은_묶음은_다시_열어도_접혀_있다() throws {
        var contents = VaultContents()
        let parent = try contents.createCategory("비공개 이름"), child = try contents.createCategory("상용", under: parent.id)
        let sections = CategorySection.make([item("A", parent), item("B", child), item("C")], categories: contents.categories)
        XCTAssertEqual(sections.map(\.count), [2, 1])
        var folded = FoldedSections()
        folded.toggle(sections[0].children[0])
        folded.toggle(sections[1])
        XCTAssertFalse(folded.rawValue.contains("비공개"))
        var reopened = FoldedSections(rawValue: folded.rawValue)
        XCTAssertFalse(reopened.contains(sections[0]))
        XCTAssertTrue(reopened.contains(sections[0].children[0]))
        XCTAssertTrue(reopened.contains(sections[1]), "카테고리 없는 묶음도 접는다")
        reopened.toggle(sections[1])
        XCTAssertFalse(reopened.contains(sections[1]))
    }

    // 상황: 목록에서 이름만 바로 고친다. 기대: 이름만 바뀐다. 빈 이름과 지운 항목은 거절한다.
    func test_목록에서_이름만_고친다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        let id = draft.item.id
        try contents.renameItem(id: id, to: " 새 이름 ")
        var expected = draft.item
        expected.name = "새 이름"
        XCTAssertEqual(contents.item(id: id), expected)
        XCTAssertThrowsError(try contents.renameItem(id: id, to: "  "))
        contents.delete(id: id)
        XCTAssertThrowsError(try contents.renameItem(id: id, to: "다시"))
    }
}
