import XCTest
@testable import NookCore

/// 사용 기록 파일 삭제 (ADR-0053 「결정과 근거」 사용 기록 파일은 두지 않는다, #1485).
final class UsageLogTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // 상황: 이전 버전이 접속 이력을 남긴 사용 기록 파일이 있는 채로 새 앱이 시작한다.
    // 기대: 파일이 지워진다. 남으면 읽는 곳도 지우는 주기도 없는 이력이 디스크에 계속 남는다.
    // 같은 폴더의 다른 파일(금고)은 그대로다.
    func test_앱_시작_때_이전_사용_기록_파일을_지운다() throws {
        let log = directory.appendingPathComponent("usage.log")
        let neighbor = directory.appendingPathComponent("vault.nook")
        FileManager.default.createFile(atPath: log.path, contents: Data("{\"item\":\"dev/api\"}\n".utf8))
        FileManager.default.createFile(atPath: neighbor.path, contents: Data("x".utf8))

        XCTAssertTrue(try PreviousUsageLog.remove(at: log))
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: neighbor.path))
    }

    // 상황: 처음 설치했거나 이미 지운 뒤 앱이 다시 시작한다.
    // 기대: 없는 파일은 실패가 아니다. 실패로 다루면 시작할 때마다 오류 로그가 남는다.
    func test_사용_기록_파일이_없으면_아무것도_하지_않는다() throws {
        XCTAssertFalse(try PreviousUsageLog.remove(at: directory.appendingPathComponent("usage.log")))
    }

    // 기본 경로는 이전 버전이 쓰던 자리다. 다른 자리를 지우면 남은 파일을 못 지운다.
    func test_기본_경로는_이전_버전의_사용_기록_자리다() {
        XCTAssertTrue(PreviousUsageLog.defaultURL.path.hasSuffix("Library/Application Support/Nook/usage.log"))
    }
}
