import XCTest
@testable import PasswordsCore

/// 웹 변경이 실패해도 지금 암호가 남아야 한다. 확정 전에는 항목이 바뀌지 않는다 (#1422).
final class RotationTests: XCTestCase {
    private var current: InMemoryStore!
    private var pending: InMemoryStore!
    private var rotation: Rotation!
    private let host = try! HostName(normalizing: "localhost:8443")

    override func setUpWithError() throws {
        current = InMemoryStore()
        pending = InMemoryStore()
        rotation = Rotation(current: current, pending: pending)
        try current.put(CredentialEntry(host: host, username: "user", password: fixtureValue(1)))
    }

    func test_시작하면_보류에만_두고_지금_암호는_그대로다() throws {
        let proposed = try rotation.start(host: host) { fixtureValue(2) }
        XCTAssertEqual(proposed, fixtureValue(2))
        XCTAssertEqual(try current.get(host: host)?.password, fixtureValue(1))
        XCTAssertEqual(try pending.get(host: host)?.password, fixtureValue(2))
        XCTAssertEqual(try rotation.pendingPassword(host: host), fixtureValue(2))
        XCTAssertEqual(try rotation.pendingHosts(), [host])
    }

    func test_확정하면_보류_암호가_항목의_암호가_되고_보류가_비워진다() throws {
        try rotation.start(host: host) { fixtureValue(2) }
        try rotation.confirm(host: host)
        XCTAssertEqual(try current.get(host: host)?.password, fixtureValue(2))
        XCTAssertEqual(try current.get(host: host)?.username, "user")
        XCTAssertNil(try pending.get(host: host))
    }

    func test_취소하면_보류만_지우고_항목은_그대로다() throws {
        try rotation.start(host: host) { fixtureValue(2) }
        try rotation.cancel(host: host)
        XCTAssertEqual(try current.get(host: host)?.password, fixtureValue(1))
        XCTAssertNil(try pending.get(host: host))
    }

    // 다시 시작하면 보류가 새 값으로 바뀐다. 두 번째 값으로 웹을 바꿨다면 그 값이 확정돼야 한다.
    func test_다시_시작하면_보류가_새_값으로_바뀐다() throws {
        try rotation.start(host: host) { fixtureValue(2) }
        try rotation.start(host: host) { fixtureValue(3) }
        try rotation.confirm(host: host)
        XCTAssertEqual(try current.get(host: host)?.password, fixtureValue(3))
    }

    func test_항목이_없거나_보류가_없으면_실패한다() throws {
        let other = try HostName(normalizing: "other.example.com")
        XCTAssertThrowsError(try rotation.start(host: other) { fixtureValue(2) }) { XCTAssertEqual($0 as? Rotation.Failure, .notRegistered) }
        XCTAssertThrowsError(try rotation.confirm(host: host)) { XCTAssertEqual($0 as? Rotation.Failure, .noPending) }
        XCTAssertThrowsError(try rotation.pendingPassword(host: host)) { XCTAssertEqual($0 as? Rotation.Failure, .noPending) }
        XCTAssertEqual(try current.get(host: host)?.password, fixtureValue(1))
    }
}
