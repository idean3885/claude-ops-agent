import XCTest
@testable import NookCore

/// 이전 형식(형식 1) 금고를 열어 편집 · 저장한다 (#1509). 금고 파일은 처음 저장할 때까지 이전 형식으로 남아, 열 때마다 새로 옮겨 읽는다.
final class LegacyVaultEditTests: XCTestCase {
    private let itemID = UUID()

    private func legacyData() throws -> Data {
        let item: [String: Any] = [
            "id": itemID.uuidString, "environment": "", "name": "앱키", "destination": ["none": [String: Any]()],
            "fields": [["name": "Appkey", "value": fixtureValue(1), "isSecret": true],
                       ["name": "user", "value": "dummy-user", "isSecret": false]],
            "inputOrder": [["field": ["name": "Appkey"]]],
        ]
        return try JSONSerialization.data(withJSONObject: ["formatVersion": 1, "items": [item], "pending": [Any]()])
    }

    private func open() throws -> VaultContents {
        try JSONDecoder().decode(VaultContents.self, from: try legacyData())
    }

    // 상황: 이전 형식 금고의 항목을 편집 화면으로 열고, 값은 두고 용도만 바꿔 저장한다. 저장은 금고를 다시 읽어서 한다.
    // 기대: 저장되고 값이 그대로다. 열 때마다 값 id 가 달라지면 필드가 가리키는 값이 없어 저장이 거부된다.
    func test_이전_금고의_항목을_값은_두고_고쳐_저장한다() throws {
        let opened = try open()
        var form = RegisterForm.replacing(try XCTUnwrap(opened.item(id: itemID)), in: opened)
        form.fields[0].purpose = .appKey
        var contents = try open()
        try contents.save(try form.build())
        XCTAssertEqual(contents.item(id: itemID)?.fields[0].purpose, .appKey)
        XCTAssertTrue(contents.text(contents.item(id: itemID), "Appkey") == fixtureValue(1))
    }

    // 상황: 같은 이전 형식 금고를 두 번 연다.
    // 기대: 같은 본문이고, 필드마다 다른 값을 가리킨다.
    func test_이전_금고는_열_때마다_같은_값_id_로_옮긴다() throws {
        let first = try open()
        XCTAssertTrue(first == (try open()))
        XCTAssertEqual(Set(first.values.map(\.id)).count, 2)
    }
}
