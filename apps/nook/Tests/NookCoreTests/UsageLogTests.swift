import XCTest
@testable import NookCore

/// 사용 기록 (ADR-0053 「컨테이너 다이어그램」 사용 기록: 값 없음, #1468).
final class UsageLogTests: XCTestCase {
    // 기록은 한 줄에 하나인 JSON 이고 시각 · 항목 · 명령 · 허용/거부 · 종료 코드 · 호출 pid 를 담는다.
    // 같은 사용자의 다른 프로그램이 읽지 못하게 0600 으로 만든다.
    func test_사용_기록은_한_줄_JSON_으로_덧붙이고_0600_이다() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = UsageLogFile(url: directory.appendingPathComponent("Nook/usage.log"))
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        try file.append(UsageEntry(time: time, item: "dev/api", command: "/usr/bin/curl", decision: .allowed, exitCode: 0, callerPID: 7))
        try file.append(UsageEntry(time: time, item: "dev/api", command: "/bin/cat", decision: .denied, reason: "not-allowed", callerPID: 8))

        let lines = try String(contentsOf: file.url, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, [
            #"{"callerPID":7,"command":"/usr/bin/curl","decision":"allowed","exitCode":0,"item":"dev/api","time":"2027-01-15T08:00:00Z"}"#,
            #"{"callerPID":8,"command":"/bin/cat","decision":"denied","item":"dev/api","reason":"not-allowed","time":"2027-01-15T08:00:00Z"}"#,
        ])
        let permissions = try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
    }
}
