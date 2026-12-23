import XCTest
@testable import NookCore

/// 태그와 태그 순서 (ADR-0062, #1571).
final class VaultTagTests: XCTestCase {
    private func item(_ name: String, _ tags: [VaultTag] = []) -> VaultItem {
        VaultItem(environment: "", name: name, destination: .none, fields: [], inputOrder: [], tagIDs: tags.map(\.id))
    }

    private func layout(_ contents: VaultContents, _ items: [VaultItem]) -> [String] {
        TagGroup.make(items, tags: contents.tags).map { "\($0.tag?.name ?? "-"): \($0.items.map(\.name).joined(separator: ","))" }
    }

    // 상황: 태그를 여러 개 붙인 항목과 태그 없는 항목이 섞여 있고, 항목마다 붙인 차례가 다르다.
    // 기대: 태그 순서대로 묶이고 항목은 가장 앞선 태그에 한 번만 보인다. 묶음 안과 태그 없는 항목은 이름순이고, 태그 없는 항목이 맨 끝이다.
    func test_목록은_태그_순서대로_묶이고_붙인_차례는_영향을_주지_않는다() throws {
        var contents = VaultContents()
        let google = try contents.createTag("구글"), insta = try contents.createTag("인스타"), work = try contents.createTag("업무")
        let items = [item("메모 10"), item("서버", [work]), item("계정 B", [google]), item("계정 A", [work, google]), item("사진", [insta]), item("메모 2")]
        XCTAssertEqual(layout(contents, items), ["구글: 계정 A,계정 B", "인스타: 사진", "업무: 서버", "-: 메모 2,메모 10"])

        try contents.moveTag(id: work.id, to: 0)
        XCTAssertEqual(contents.tags.map(\.name), ["업무", "구글", "인스타"])
        XCTAssertEqual(layout(contents, items), ["업무: 계정 A,서버", "구글: 계정 B", "인스타: 사진", "-: 메모 2,메모 10"])
        XCTAssertEqual(contents.tags(of: items[3]).map(\.name), ["업무", "구글"])
    }

    // 상황: 태그를 붙인 항목의 상세를 연다. 태그 없는 항목의 상세도 연다.
    // 기대: 상세에도 목록과 같은 순서로 보인다. 보이지 않으면 태그를 확인하려고 수정 화면까지 들어가야 한다.
    func test_상세에도_항목의_태그가_태그_순서대로_보인다() throws {
        var contents = VaultContents()
        let first = try contents.createTag("구글"), second = try contents.createTag("업무")
        XCTAssertEqual(ItemOverview.make(item("계정", [second, first]), in: contents, at: Date()).tags, [first, second])
        XCTAssertEqual(ItemOverview.make(item("메모"), in: contents, at: Date()).tags, [])
    }

    // 상황: 항목을 등록하다가 있는 태그와 같은 이름을 다시 친다. 기대: 새로 만들지 않고 있는 태그를 알려 준다.
    func test_같은_이름의_태그는_만들지_않는다() throws {
        var contents = VaultContents()
        let tag = try contents.createTag(" Google ")
        XCTAssertEqual(tag.name, "Google")
        for same in ["google", "GOOGLE  ", "Google"] {
            XCTAssertThrowsError(try contents.createTag(same)) { XCTAssertEqual($0 as? VaultTag.Rejection, .duplicateName(tag.id)) }
        }
        XCTAssertNoThrow(try contents.renameTag(id: tag.id, to: "google"), "대소문자만 고치는 것은 자기 자신이라 된다")
        try contents.createTag("구글")
        XCTAssertThrowsError(try contents.createTag("구글".decomposedStringWithCanonicalMapping))
        XCTAssertThrowsError(try contents.createTag("  ")) { XCTAssertEqual($0 as? VaultTag.Rejection, .emptyName) }
    }

    // 상황: 새 태그를 만들며 순서를 정하거나 정하지 않는다. 기대: 정하면 그 자리, 정하지 않으면 맨 뒤다.
    func test_새_태그는_정한_자리나_맨_뒤에_들어간다() throws {
        var contents = VaultContents()
        for name in ["가", "나"] { try contents.createTag(name) }
        try contents.createTag("다")
        try contents.createTag("라", at: 1)
        XCTAssertEqual(contents.tags.map(\.name), ["가", "라", "나", "다"])
    }

    // 상황: 태그 수 · 이름 길이 · 항목당 태그 수가 상한에 닿았다. 기대: 상한까지는 되고 넘는 것만 거절된다.
    func test_상한을_넘는_태그는_만들거나_붙이지_못한다() throws {
        var contents = VaultContents()
        let tags = try (1...VaultTag.totalLimit).map { try contents.createTag("태그 \($0)") }
        XCTAssertThrowsError(try contents.createTag("하나 더")) { XCTAssertEqual($0 as? VaultTag.Rejection, .tooManyTags) }
        XCTAssertNoThrow(try contents.renameTag(id: tags[0].id, to: String(repeating: "가", count: VaultTag.nameLimit)))
        XCTAssertThrowsError(try contents.renameTag(id: tags[0].id, to: String(repeating: "가", count: VaultTag.nameLimit + 1))) {
            XCTAssertEqual($0 as? VaultTag.Rejection, .nameTooLong)
        }
        let typed = TagInput("하나 더", tags: contents.tags, attached: [])
        XCTAssertNil(typed.creatable)
        XCTAssertEqual(typed.notice, VaultTag.Rejection.tooManyTags.text)
        var draft = try webItem()
        draft.item.tagIDs = tags.prefix(VaultTag.perItemLimit).map(\.id)
        XCTAssertNoThrow(try contents.save(draft))
        draft.item.tagIDs = tags.prefix(VaultTag.perItemLimit + 1).map(\.id)
        XCTAssertThrowsError(try contents.save(draft)) { XCTAssertEqual($0 as? VaultTag.Rejection, .tooManyOnItem) }
    }

    // 상황: 상한을 낮춘 버전으로 업데이트해, 이미 상한보다 많은 태그가 붙은 항목의 이름을 고쳐 저장한다.
    // 기대: 붙어 있던 태그는 그대로 저장되고, 더 붙이는 것만 거절된다. 자르면 사람이 모르는 사이 태그를 잃는다.
    func test_이미_상한을_넘은_태그는_자르지_않는다() throws {
        var full = VaultContents()
        let tags = try (0..<VaultTag.perItemLimit + 2).map { try full.createTag("태그 \($0)") }
        var draft = try webItem()
        try full.save(draft)
        var stored = try XCTUnwrap(full.item(id: draft.item.id))
        stored.tagIDs = tags.dropLast().map(\.id)
        var contents = VaultContents(tags: tags, items: [stored], values: full.values)
        stored.name = "바꾼 이름"
        try contents.save(stored)
        XCTAssertEqual(contents.item(id: stored.id)?.tagIDs, tags.dropLast().map(\.id))
        draft.item.tagIDs = tags.map(\.id)
        XCTAssertThrowsError(try contents.save(draft)) { XCTAssertEqual($0 as? VaultTag.Rejection, .tooManyOnItem) }
    }

    // 상황: 태그를 붙인 항목의 수정 화면을 열어 둔 사이 그 태그를 지우고, 항목을 저장한다.
    // 기대: 항목은 남고 지운 태그만 떨어진다. 저장도 된다.
    func test_태그를_지워도_항목은_남고_열어_둔_수정도_저장된다() throws {
        var contents = VaultContents()
        let kept = try contents.createTag("남김"), removed = try contents.createTag("지움")
        var draft = try webItem()
        draft.item.tagIDs = [removed.id, kept.id, kept.id]
        try contents.save(draft)
        let form = RegisterForm.replacing(try XCTUnwrap(contents.item(id: draft.item.id)), in: contents)
        contents.deleteTag(id: removed.id)
        XCTAssertEqual(contents.item(id: draft.item.id)?.tagIDs, [kept.id])
        try contents.save(try form.build())
        XCTAssertEqual(contents.item(id: draft.item.id)?.tagIDs, [kept.id])
    }

    // 상황: 등록 화면의 태그 칸에 글자를 친다. 기대: 있는 태그는 고르고, 없는 이름만 새로 만들 수 있다. 이미 붙인 태그는 다시 고르지 않는다.
    func test_친_글자로_있는_태그를_고르거나_새로_만든다() throws {
        var contents = VaultContents()
        let google = try contents.createTag("Google"), work = try contents.createTag("업무")
        XCTAssertEqual(TagInput("", tags: contents.tags, attached: []).suggestions, contents.tags)
        let partial = TagInput("goo", tags: contents.tags, attached: [])
        XCTAssertEqual(partial.suggestions, [google])
        XCTAssertNil(partial.exact)
        XCTAssertEqual(partial.creatable, "goo")
        let same = TagInput(" google ", tags: contents.tags, attached: [])
        XCTAssertEqual(same.exact, google)
        XCTAssertNil(same.creatable)
        let attached = TagInput("업무", tags: contents.tags, attached: [work.id])
        XCTAssertNil(attached.exact)
        XCTAssertNil(attached.creatable)
        XCTAssertNotNil(attached.notice)
        let full = TagInput("새것", tags: contents.tags, attached: (0..<VaultTag.perItemLimit).map { _ in UUID() })
        XCTAssertNil(full.creatable)
        XCTAssertEqual(full.notice, VaultTag.Rejection.tooManyOnItem.text)
    }

    // 상황: 목록에서 이름만 바로 고친다. 기대: 이름만 바뀐다. 빈 이름과 삭제 예정 항목은 거절한다.
    func test_목록에서_이름만_고친다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        let id = draft.item.id
        try contents.renameItem(id: id, to: " 새 이름 ")
        var expected = draft.item
        expected.name = "새 이름"
        XCTAssertEqual(contents.item(id: id), expected)
        XCTAssertThrowsError(try contents.renameItem(id: id, to: "  "))
        contents.delete(id: id, at: Date())
        XCTAssertThrowsError(try contents.renameItem(id: id, to: "다시"))
    }
}
