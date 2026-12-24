import XCTest
@testable import NookCore

/// 항목 삭제 (ADR-0064, docs/design/secrets.md 「흐름」 삭제, #1576).
final class ItemDeletionTests: XCTestCase {
    // 상황: 사람이 「삭제」를 누르고 습관대로 확인 버튼을 누른다.
    // 기대: 체크 박스를 켜기 전에는 지울 수 없고, 켰다가 끄면 다시 막힌다. 새로 열면 늘 꺼진 채다.
    // 버튼만 있는 확인은 손에 익으면 읽지 않고 눌러, 복구할 수 없는 삭제를 막지 못한다.
    func test_체크_박스를_켜야만_삭제할_수_있다() {
        var confirmation = DeletionConfirmation(item: "dev · 콘솔", removing: [])
        XCTAssertFalse(confirmation.allowsDeletion)
        confirmation.acknowledged = true
        XCTAssertTrue(confirmation.allowsDeletion)
        confirmation.acknowledged = false
        XCTAssertFalse(confirmation.allowsDeletion)
        XCTAssertFalse(DeletionConfirmation(item: "dev · 콘솔", removing: []).allowsDeletion)
    }

    // 상황: 확인 대화상자를 읽는다. 기대: 어느 항목인지, 복구할 수 없다는 것, 함께 지워지는 값이 보인다. 값의 내용은 없다.
    func test_확인은_항목_이름과_함께_지워질_값을_알린다() throws {
        let draft = try webItem(password: fixtureValue(1))
        let contents = try vaultContents(draft)
        let confirmation = DeletionConfirmation(item: ItemLabel.text(draft.item), removing: contents.pathsRemoved(withItem: draft.item.id))
        XCTAssertEqual(confirmation.title, "「dev · 콘솔」 항목을 삭제할까요?")
        XCTAssertTrue(confirmation.detail.contains("복구할 수 없습니다"))
        XCTAssertTrue(confirmation.detail.contains("이 항목만 쓰는 값 2개"))
        XCTAssertFalse(confirmation.detail.contains(fixtureValue(1)))
        XCTAssertFalse(DeletionConfirmation(item: "빈 항목", removing: []).detail.contains("값"))
    }

    // 상황: 항목을 지우고 금고 파일을 다시 연다. 기대: 항목과 그 항목만 쓰던 값이 바로 없어지고, 나머지는 그대로다.
    func test_삭제하면_항목과_그_항목만_쓰던_값이_바로_없어진다() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-delete-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let draft = try webItem(password: fixtureValue(1)), kept = try webItem(name: "남는 항목", password: fixtureValue(2))
        let vault = try setUpVault(at: directory.appendingPathComponent("vault.nook"), keys: FixedKeySource())
        try vault.save(try vaultContents(draft, kept))
        try vault.update { $0.delete(id: draft.item.id) }
        let contents = try vault.load()
        XCTAssertEqual(contents.items.map(\.name), ["남는 항목"])
        XCTAssertFalse(contents.values.contains { $0.content == fixtureValue(1) })
        XCTAssertEqual(contents.text(contents.item(id: kept.item.id), "암호"), fixtureValue(2))
        let before = contents
        try vault.update { $0.delete(id: draft.item.id) }
        XCTAssertEqual(try vault.load(), before, "없는 항목을 지워도 달라지지 않는다")
    }
}
