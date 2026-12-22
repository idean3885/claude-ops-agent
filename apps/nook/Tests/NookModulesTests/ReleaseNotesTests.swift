import XCTest
@testable import NookModules

/// 업데이트 뒤 처음 한 번 보이는 바뀐 점 (#1552).
final class ReleaseNotesTests: XCTestCase {
    /// bump.sh release 가 끊은 절을 그대로 읽는다. 두 쪽의 형식이 어긋나면 여기서 깨진다.
    func testReadsSectionCutByBumpRelease() throws {
        let lab = FileManager.default.temporaryDirectory.appendingPathComponent("nook-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: lab, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: lab) }
        try "0.2.3\n".write(to: lab.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        try "# 변경 기록\n\n## 0.2.3 (2026-01-01)\n\n- 이전\n".write(to: lab.appendingPathComponent("CHANGELOG.md"), atomically: true, encoding: .utf8)
        try bump(lab, "add", "minor", "capture", "feat", "12", "단축키 변경")
        try bump(lab, "add", "patch", "secrets", "fix", "13", "첫 글자 누락 수정")
        try bump(lab, "add", "patch", "secrets", "feat", "14", "버튼 이름 변경")
        try bump(lab, "add", "patch", "nook", "feat", "15", "바뀐 점 안내")
        try bump(lab, "release")

        let changelog = try String(contentsOf: lab.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        XCTAssertTrue(changelog.contains("- 단축키 변경 ([#12](https://github.com/idean3885/claude-ops-agent/issues/12))"))
        let notes = try XCTUnwrap(ReleaseNotes.parse(changelog, version: "0.3.0"))
        XCTAssertEqual(notes.products, [
            .init(name: "Nook", features: ["바뀐 점 안내"], fixes: []),
            .init(name: "Secrets", features: ["버튼 이름 변경"], fixes: ["첫 글자 누락 수정"]),
            .init(name: "Capture", features: ["단축키 변경"], fixes: []),
        ])
        XCTAssertEqual(ReleaseNotes.parse(changelog, version: "0.2.3")?.products, [.init(name: "", features: ["이전"], fixes: [])])
        XCTAssertNil(ReleaseNotes.parse(changelog, version: "9.9.9"))
    }

    func testRefusesSpecialCharactersAndSentenceEndings() throws {
        let lab = FileManager.default.temporaryDirectory.appendingPathComponent("nook-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: lab, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: lab) }
        try "0.2.3\n".write(to: lab.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        try "# 변경 기록\n".write(to: lab.appendingPathComponent("CHANGELOG.md"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try bump(lab, "add", "patch", "secrets", "fix", "1", "「붙여 넣기」 수정"))
        XCTAssertThrowsError(try bump(lab, "add", "patch", "secrets", "fix", "1", "결함을 고친다"))
        XCTAssertThrowsError(try bump(lab, "add", "patch", "secrets", "fix", "1", String(repeating: "가", count: 61)))
        XCTAssertThrowsError(try bump(lab, "add", "patch", "secrets", "fix", "이슈 번호 없이"))
        XCTAssertThrowsError(try bump(lab, "add", "patch", "secrets", "이슈", "1", "분류 오류"))
        XCTAssertThrowsError(try bump(lab, "add", "patch", "fix", "1", "제품 없이"))
        XCTAssertThrowsError(try bump(lab, "add", "patch", "vault", "fix", "1", "없는 제품"))
    }

    /// bump.sh 의 제품 목록은 Nook(셸 · 공통) 다음에 Nook 앱의 모듈 목록과 같은 id · 이름 · 순서다.
    /// 모듈을 더하고 목록을 고치지 않으면 그 모듈의 바뀐 점을 기록할 수 없다.
    func testProductsFollowModuleList() throws {
        let script = try String(contentsOf: Self.script, encoding: .utf8)
        let line = try XCTUnwrap(script.components(separatedBy: "\n").first { $0.hasPrefix("PRODUCTS = ") })
        let expected = [("nook", ReleaseNotes.shellProduct)] + Module.all.map { ($0.id, $0.name) }
        XCTAssertEqual(line, "PRODUCTS = {" + expected.map { "\"\($0.0)\": \"\($0.1)\"" }.joined(separator: ", ") + "}")
    }

    func testShowsOncePerVersionAndNotOnFreshInstall() {
        XCTAssertEqual(ReleaseNotesGate.decide(seen: nil, current: "0.34.0", usedBefore: false), .markSeen)
        XCTAssertEqual(ReleaseNotesGate.decide(seen: nil, current: "0.34.0", usedBefore: true), .show)
        XCTAssertEqual(ReleaseNotesGate.decide(seen: "0.33.0", current: "0.34.0", usedBefore: true), .show)
        XCTAssertEqual(ReleaseNotesGate.decide(seen: "0.34.0", current: "0.34.0", usedBefore: true), .none)
    }

    private static let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts/bump.sh")

    private func bump(_ lab: URL, _ args: String...) throws {
        let script = Self.script
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path] + args
        process.environment = ["NOOK_BUMP_DIR": lab.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let reason = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw NSError(domain: "bump", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: reason])
        }
    }
}
