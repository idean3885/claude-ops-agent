import XCTest
@testable import NookCore

/// Secrets 를 삭제할 때 지우는 것 (docs/removal-policy.md, #1565).
final class VaultRemovalTests: XCTestCase {
    private var root: URL!
    private var support: URL { root.appendingPathComponent("Nook") }
    private var defaultFolder: URL { root.appendingPathComponent("Documents/Nook 백업", isDirectory: true) }
    private var chosenFolder: URL { root.appendingPathComponent("disk", isDirectory: true) }
    private var keyRoot: URL { root.appendingPathComponent("nook-run") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nook-removal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: chosenFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func removal() -> VaultRemoval {
        VaultRemoval(support: support, defaultFolder: defaultFolder, keyFiles: RunKeyFiles(root: keyRoot))
    }

    /// 금고를 만들고 folder 를 백업 폴더로 정한다.
    private func makeVault(backingUpTo folder: URL) throws {
        let vault = try setUpVault(at: support.appendingPathComponent("vault.nook"),
                                   backup: VaultBackup(defaultFolder: defaultFolder) { folder }, header: recoverySlotHeader())
        XCTAssertEqual(vault.lastBackup, .copied)
        try NookSettings(backupFolderPath: folder.path).save(to: support.appendingPathComponent("settings.json"))
        for name in ["password-rules.json", "remaining-originals.json", ".vault.nook.A.tmp"] {
            try Data("x".utf8).write(to: support.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(at: keyRoot, withIntermediateDirectories: true)
    }

    func test_백업까지_지우면_금고와_백업과_꺼낸_파일_키가_남지_않는다() throws {
        try makeVault(backingUpTo: defaultFolder)
        XCTAssertEqual(removal().backups.count, 1)
        try removal().remove(deletingBackups: true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.path), [])
        XCTAssertFalse(exists(defaultFolder))
        XCTAssertFalse(exists(keyRoot))
    }

    func test_백업을_남기면_금고만_지운다() throws {
        try makeVault(backingUpTo: defaultFolder)
        let backups = removal().backups
        try removal().remove(deletingBackups: false)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.path), [])
        XCTAssertEqual(backups.map(exists), [true])
    }

    // 사람이 고른 폴더에는 다른 파일이 있다. 폴더째 지우면 그것까지 사라진다.
    func test_고른_폴더에서는_이_금고의_사본만_지운다() throws {
        try makeVault(backingUpTo: chosenFolder)
        let mine = chosenFolder.appendingPathComponent("사진.jpg"), other = chosenFolder.appendingPathComponent("0123456789abcdef")
        for url in [mine, other] { try Data("x".utf8).write(to: url) }
        try removal().remove(deletingBackups: true)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: chosenFolder.path)), [mine.lastPathComponent, other.lastPathComponent])
    }

    func test_기본_폴더도_다른_파일이_있으면_폴더를_둔다() throws {
        try makeVault(backingUpTo: defaultFolder)
        let mine = defaultFolder.appendingPathComponent("메모.txt")
        try Data("x".utf8).write(to: mine)
        try removal().remove(deletingBackups: true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: defaultFolder.path), [mine.lastPathComponent])
    }

    // 백업 폴더를 바꾸면 이전 사본은 기본 폴더에 남아 있다. 사람은 그것을 잊는다.
    func test_폴더를_바꾸기_전에_기본_폴더에_둔_사본도_찾는다() throws {
        try makeVault(backingUpTo: defaultFolder)
        let first = try XCTUnwrap(removal().backups.first)
        try FileManager.default.copyItem(at: first, to: chosenFolder.appendingPathComponent(first.lastPathComponent))
        try NookSettings(backupFolderPath: chosenFolder.path).save(to: support.appendingPathComponent("settings.json"))
        XCTAssertEqual(removal().backups.count, 2)
        try removal().remove(deletingBackups: true)
        XCTAssertFalse(exists(defaultFolder))
        XCTAssertTrue(exists(chosenFolder), "사람이 고른 폴더는 비어도 둔다")
    }

    func test_빠진_디스크의_백업_폴더를_알린다() throws {
        try makeVault(backingUpTo: chosenFolder)
        XCTAssertNil(removal().missingFolder)
        try FileManager.default.removeItem(at: chosenFolder)
        XCTAssertEqual(removal().missingFolder?.path, chosenFolder.path)
    }

    // 백업을 지우지 못했는데 금고를 먼저 지우면, 다시 삭제할 때 어느 사본이 이 금고의 것인지 알 수 없다.
    func test_백업을_지우지_못하면_금고가_남는다() throws {
        try makeVault(backingUpTo: chosenFolder)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: chosenFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: chosenFolder.path) }
        XCTAssertThrowsError(try removal().remove(deletingBackups: true))
        XCTAssertTrue(exists(support.appendingPathComponent("vault.nook")))
    }

    func test_금고가_없으면_물을_백업도_없고_그대로_끝난다() throws {
        XCTAssertEqual(removal().backups, [])
        XCTAssertNoThrow(try removal().remove(deletingBackups: false))
    }
}
