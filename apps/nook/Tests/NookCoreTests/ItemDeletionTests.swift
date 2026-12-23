import XCTest
@testable import NookCore

/// 삭제 예정 · 복구 (ADR-0053 「도메인」 삭제 예정, docs/design/secrets.md 「흐름」 삭제 · 복구, ADR-0053 「결정과 근거」 10분 삭제 예정, #1485).
final class ItemDeletionTests: XCTestCase {
    private let clock = TestClock()
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-delete-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // 상황: 사람이 항목을 지운다.
    // 기대: 10분 동안 삭제 예정으로 남아 보이는 목록(단축키 · 에이전트)에서 빠지고, 그 안에 복구하면 값까지 그대로 돌아온다.
    // 바로 지우면 실수 삭제를 되살릴 길이 없다(백업은 최신 사본 하나다).
    func test_지운_항목은_보이는_목록에서_빠지고_10분_안에_복구하면_그대로_돌아온다() throws {
        let draft = try webItem(password: fixtureValue(1))
        var contents = try vaultContents(draft, try webItem(name: "남는 항목"))
        contents.delete(id: draft.item.id, at: clock.now)

        XCTAssertEqual(contents.visibleItems.map(\.name), ["남는 항목"])
        XCTAssertNotNil(contents.item(id: draft.item.id)?.deletionRequestedAt)

        clock.advance(VaultContents.deletionGrace - 1)
        XCTAssertEqual(contents.purge(at: clock.now), [], "10분 전에는 지우지 않는다")
        try contents.restore(id: draft.item.id, at: clock.now)
        XCTAssertEqual(Set(contents.visibleItems.map(\.name)), ["콘솔", "남는 항목"])
        XCTAssertEqual(try contents.typingSteps(for: draft.item), [.text("dummy-user"), .tab, .text(fixtureValue(1))])
    }

    // 상황: 지운 지 10분이 지난다.
    // 기대: purge 가 금고에서 항목과 그 항목만 쓰던 값을 지우고, 복구는 거부한다. 남기면 지운 자격 증명이 금고 · 백업에 계속 실린다.
    func test_10분이_지나면_금고에서_지우고_복구하지_않는다() throws {
        let draft = try webItem(password: fixtureValue(1))
        var contents = try vaultContents(draft, try webItem(name: "남는 항목", password: fixtureValue(2)))
        contents.delete(id: draft.item.id, at: clock.now)
        clock.advance(VaultContents.deletionGrace)

        XCTAssertThrowsError(try contents.restore(id: draft.item.id, at: clock.now)) {
            XCTAssertEqual($0 as? VaultContents.DeletionRejection, .expired)
        }
        XCTAssertEqual(contents.purge(at: clock.now), [draft.item.id])
        XCTAssertNil(contents.item(id: draft.item.id))
        XCTAssertFalse(contents.values.contains { $0.content == fixtureValue(1) })
        XCTAssertTrue(contents.values.contains { $0.content == fixtureValue(2) })
        XCTAssertThrowsError(try contents.restore(id: draft.item.id, at: clock.now)) {
            XCTAssertEqual($0 as? VaultContents.DeletionRejection, .unknownItem)
        }
    }

    // 상황: 항목을 지운 직후 앱이 꺼지고, 10분이 지난 뒤 다시 켜져 금고를 연다(금고 파일을 거친다).
    // 기대: 켜질 때의 purge 가 그 항목을 바로 지운다. 꺼져 있던 동안의 시간을 세지 않으면 지운 항목이 계속 남는다.
    func test_앱이_꺼졌다_켜질_때_10분이_지났으면_바로_지운다() throws {
        let url = directory.appendingPathComponent("vault.nook")
        let keys = FixedKeySource()
        let draft = try webItem(password: fixtureValue(1))
        let before = try setUpVault(at: url, keys: keys)
        try before.update { contents in
            try contents.save(draft)
            contents.delete(id: draft.item.id, at: clock.now)
        }

        let restarted = VaultFile(url: url, keySource: keys)
        XCTAssertNotNil(try restarted.load().item(id: draft.item.id), "꺼져 있는 동안에는 아무것도 지우지 않는다")
        clock.advance(60 * 60)
        let purged = try restarted.update { $0.purge(at: clock.now) }
        XCTAssertEqual(purged, [draft.item.id])
        XCTAssertNil(try restarted.load().item(id: draft.item.id))
        XCTAssertEqual(try restarted.load().values, [])
    }

    // 상황: 포커스된 목록에서 항목 셋을 차례로 지우고 ⌘Z 를 누른다. 다른 목록의 삭제 예정 항목도 있다.
    // 기대: 그 목록의 가장 최근 삭제부터 하나씩 되살리고, 다른 목록 · 10분이 지난 항목은 되살리지 않는다.
    // 오래된 것부터 되살리면 방금 지운 실수를 바로잡지 못한다.
    func test_cmd_Z_는_포커스된_목록의_삭제_예정을_최근_것부터_하나씩_되살린다() throws {
        let old = try webItem(name: "오래된 삭제")
        let first = try webItem(name: "첫째")
        let second = try webItem(name: "둘째")
        let outside = try webItem(name: "다른 목록")
        var contents = try vaultContents(old, first, second, outside)
        contents.delete(id: old.item.id, at: clock.now)
        clock.advance(VaultContents.deletionGrace)
        contents.delete(id: first.item.id, at: clock.now)
        clock.advance(1)
        contents.delete(id: outside.item.id, at: clock.now)
        clock.advance(1)
        contents.delete(id: second.item.id, at: clock.now)
        clock.advance(1)

        let focused: Set<UUID> = [old.item.id, first.item.id, second.item.id]
        XCTAssertEqual(contents.restoreMostRecent(among: focused, at: clock.now)?.name, "둘째")
        XCTAssertEqual(contents.restoreMostRecent(among: focused, at: clock.now)?.name, "첫째")
        XCTAssertNil(contents.restoreMostRecent(among: focused, at: clock.now), "10분이 지난 삭제는 되살리지 않는다")
        XCTAssertNotNil(contents.item(id: outside.item.id)?.deletionRequestedAt, "다른 목록의 삭제 예정은 그대로다")
        XCTAssertEqual(Set(contents.visibleItems.map(\.name)), ["첫째", "둘째"])
    }

    // 상황: 삭제 예정 항목을 (화면이 열려 있던 채로) 수정해 저장한다.
    // 기대: 삭제 예정은 그대로다. 수정 저장이 삭제를 풀면 지운 항목이 사람 모르게 되살아난다. 복구는 restore 로만 한다.
    func test_삭제_예정_항목을_수정해_저장해도_삭제_예정은_그대로다() throws {
        let draft = try webItem()
        var contents = try vaultContents(draft)
        var form = RegisterForm.replacing(draft.item, in: contents)
        contents.delete(id: draft.item.id, at: clock.now)
        form.memo = "메모"
        try contents.save(try form.build())
        XCTAssertEqual(contents.item(id: draft.item.id)?.deletionRequestedAt, clock.now)
        XCTAssertEqual(contents.visibleItems, [])
    }
}
