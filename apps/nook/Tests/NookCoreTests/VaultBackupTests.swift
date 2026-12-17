import XCTest
@testable import NookCore

/// 백업 (docs/design/secrets.md 「흐름」 백업, #1473): 금고 파일이 바뀔 때마다 백업 폴더에 같은 암호문 사본을 둔다.
/// 백업은 기본 폴더로 켜지고 사본 이름은 앱이 정한다.
final class VaultBackupTests: XCTestCase {
    private var directory: URL!
    private var backupFolder: URL!
    private var defaultFolder: URL!
    private var settingsFile: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-backup-\(UUID().uuidString)")
        backupFolder = directory.appendingPathComponent("backup", isDirectory: true)
        defaultFolder = directory.appendingPathComponent("Documents/Nook 백업", isDirectory: true)
        settingsFile = directory.appendingPathComponent("Nook/settings.json")
        try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var vaultURL: URL { directory.appendingPathComponent("Nook/vault.nook") }

    /// 앱과 같은 배선: 백업 폴더는 설정 파일에서 읽고, 기본 폴더는 임시 디렉토리로 바꿔 넣는다.
    private func settingsBackedVault() throws -> VaultFile {
        let settings = settingsFile!
        let backup = VaultBackup(defaultFolder: defaultFolder) { NookSettings.load(from: settings).backupFolder }
        return try setUpVault(at: vaultURL, backup: backup, header: recoverySlotHeader())
    }

    private func copyURL(in folder: URL, of vault: VaultFile) throws -> URL {
        folder.appendingPathComponent(try XCTUnwrap(VaultBackup.fileName(for: try vault.read())))
    }

    // 저장할 때마다 사본이 금고 파일과 같아야 기기를 잃어도 마지막 저장까지 복구한다.
    func test_저장할_때마다_백업_폴더의_사본이_금고_파일과_같다() throws {
        let folder = backupFolder!
        let vault = try setUpVault(at: vaultURL, backup: VaultBackup { folder }, header: recoverySlotHeader())
        let copy = try copyURL(in: folder, of: vault)
        XCTAssertEqual(try Data(contentsOf: copy), try vault.read())

        try vault.update { try $0.save(try webItem()) }
        XCTAssertEqual(vault.lastBackup, .copied)
        XCTAssertEqual(try Data(contentsOf: copy), try vault.read())
        let mode = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    // 사람이 고른 폴더가 사라져도(외장 디스크 분리) 저장은 성공해야 한다. 실패는 결과로만 알리고, 빠진 자리에 폴더를 만들지 않는다.
    func test_백업이_실패해도_저장은_되고_실패를_알린다() throws {
        let missing = directory.appendingPathComponent("unplugged", isDirectory: true)
        let vault = try setUpVault(at: vaultURL, backup: VaultBackup(defaultFolder: defaultFolder) { missing },
                                   header: recoverySlotHeader())
        let item = try webItem()
        try vault.update { try $0.save(item) }
        XCTAssertEqual(try vault.load().items, [item.item])
        XCTAssertEqual(vault.lastBackup, .failed(ENOENT))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    // 기본 폴더는 앱이 정한 자리라 없으면 만든다. 사람이 고른 폴더와 달리 만들어도 엉뚱한 자리에 생기지 않는다.
    func test_기본_폴더는_없으면_만들어_복사한다() throws {
        let folder = defaultFolder!
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let vault = try setUpVault(at: vaultURL, backup: VaultBackup(defaultFolder: folder) { folder },
                                   header: recoverySlotHeader())
        XCTAssertEqual(vault.lastBackup, .copied)
        XCTAssertEqual(try Data(contentsOf: try copyURL(in: folder, of: vault)), try vault.read())
    }

    // 폴더를 정하지 않았으면 복사하지 않는다.
    func test_백업_폴더가_없으면_복사하지_않는다() throws {
        let vault = try setUpVault(at: vaultURL, backup: VaultBackup { nil }, header: recoverySlotHeader())
        XCTAssertEqual(vault.lastBackup, .notConfigured)
    }

    // 폴더를 바꾼 직후에도 지금 금고가 새 폴더에 사본으로 있어야 다음 저장 전에 기기를 잃어도 복구한다. 이전 폴더의 사본은 지우지 않는다.
    func test_폴더를_바꾸면_새_폴더에_바로_복사하고_이전_사본은_남긴다() throws {
        let vault = try settingsBackedVault()
        try NookSettings(backupFolderPath: defaultFolder.path).save(to: settingsFile)
        XCTAssertEqual(try vault.backUpNow(), .copied)
        let oldCopy = try copyURL(in: defaultFolder, of: vault)

        try NookSettings(backupFolderPath: backupFolder.path).save(to: settingsFile)
        XCTAssertEqual(try vault.backUpNow(), .copied)
        XCTAssertEqual(try Data(contentsOf: try copyURL(in: backupFolder, of: vault)), try vault.read())
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldCopy.path))
    }

    // 기본 백업 폴더는 문서 폴더 아래 보이는 이름이다. 복구할 때 사람이 찾을 수 있어야 한다.
    func test_기본_백업_폴더는_문서_폴더의_Nook_백업이다() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertEqual(NookSettings.defaultBackupFolder.standardizedFileURL,
                       home.appendingPathComponent("Documents/Nook 백업", isDirectory: true).standardizedFileURL)
    }

    // 설정이 없으면(새 설치 · 이미 설치된 사용자) 금고를 만들거나 연 뒤 기본 폴더로 켜지고 바로 사본이 생긴다.
    func test_설정이_없으면_기본_폴더로_켜고_바로_복사한다() throws {
        let vault = try settingsBackedVault()
        XCTAssertEqual(vault.lastBackup, .notConfigured)

        let outcome = try NookSettings.enableDefaultBackup(for: vault, settingsURL: settingsFile, defaultFolder: defaultFolder)
        XCTAssertEqual(outcome, .copied)
        XCTAssertEqual(NookSettings.load(from: settingsFile).backupFolder?.standardizedFileURL, defaultFolder.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: try copyURL(in: defaultFolder, of: vault)), try vault.read())
    }

    // 사람이 이미 폴더를 골랐으면 기본 폴더로 되돌리지 않는다.
    func test_폴더가_정해져_있으면_기본_폴더로_바꾸지_않는다() throws {
        let vault = try settingsBackedVault()
        let chosen = NookSettings(backupFolderPath: backupFolder.path)
        try chosen.save(to: settingsFile)
        XCTAssertNil(try NookSettings.enableDefaultBackup(for: vault, settingsURL: settingsFile, defaultFolder: defaultFolder))
        XCTAssertEqual(NookSettings.load(from: settingsFile), chosen)
        XCTAssertFalse(FileManager.default.fileExists(atPath: defaultFolder.path))
    }

    // 금고가 아직 없으면(처음 설정 전) 설정을 쓰지 않는다. 금고를 만든 뒤 다시 불러 켠다.
    func test_금고가_없으면_기본_폴더를_정하지_않는다() throws {
        let vault = VaultFile(url: vaultURL, keySource: FixedKeySource())
        XCTAssertNil(try NookSettings.enableDefaultBackup(for: vault, settingsURL: settingsFile, defaultFolder: defaultFolder))
        XCTAssertEqual(NookSettings.load(from: settingsFile), NookSettings())
    }

    // 사본 이름은 금고마다 고정이라 같은 금고는 덮어쓰고, 용도가 드러나지 않으며, 금고가 다르면 다르다.
    func test_사본_이름은_금고마다_고정이고_용도가_드러나지_않는다() throws {
        let vault = try setUpVault(at: vaultURL, header: recoverySlotHeader())
        let name = try XCTUnwrap(VaultBackup.fileName(for: try vault.read()))
        try vault.update { try $0.save(try webItem()) }
        XCTAssertEqual(VaultBackup.fileName(for: try vault.read()), name)

        XCTAssertEqual(name.count, 16)
        XCTAssertTrue(name.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        XCTAssertFalse(name.contains("."))
        for word in ["nook", "vault", "backup", "key"] {
            XCTAssertFalse(name.lowercased().contains(word), word)
        }

        let other = try setUpVault(at: directory.appendingPathComponent("Other/vault.nook"), header: recoverySlotHeader())
        XCTAssertNotEqual(VaultBackup.fileName(for: try other.read()), name)
    }

    // 지문 변경 · 새 기기 복원은 보안 칩 자리만 바꾼다. 그래도 같은 금고라 사본 이름이 같아야 이전 사본을 덮어쓴다.
    func test_지문_변경으로_다시_감싸도_사본_이름이_같다() throws {
        let lock = VaultLock(store: FakeEnclave())
        let vault = VaultFile(url: vaultURL, keySource: lock)
        let newVault = try lock.prepareNewVault()
        try lock.create(vault, newVault)
        let before = try vault.read()
        try lock.recover(vault, code: newVault.recoveryCode)
        let after = try vault.read()

        XCTAssertNotEqual(try VaultHeader.split(before).header, try VaultHeader.split(after).header)
        XCTAssertEqual(VaultBackup.fileName(for: after), try XCTUnwrap(VaultBackup.fileName(for: before)))
    }

    // 이전 이름(vault.nook)의 사본이 백업 폴더에 있어도 건드리지 않는다. 지우는 것은 사람이다.
    func test_이전_이름의_사본은_건드리지_않는다() throws {
        let legacy = backupFolder.appendingPathComponent("vault.nook")
        try Data("legacy".utf8).write(to: legacy)
        let folder = backupFolder!
        let vault = try setUpVault(at: vaultURL, backup: VaultBackup { folder }, header: recoverySlotHeader())
        try vault.update { try $0.save(try webItem()) }
        XCTAssertEqual(try Data(contentsOf: legacy), Data("legacy".utf8))
    }

    // 설정 파일에는 폴더 경로만 담기고 다시 읽으면 같다. 없으면 백업 폴더가 없는 설정이다.
    func test_설정_파일은_백업_폴더만_담고_다시_읽으면_같다() throws {
        XCTAssertEqual(NookSettings.load(from: settingsFile), NookSettings())
        let settings = NookSettings(backupFolderPath: backupFolder.path)
        try settings.save(to: settingsFile)
        XCTAssertEqual(NookSettings.load(from: settingsFile), settings)
        XCTAssertEqual(NookSettings.load(from: settingsFile).backupFolder?.standardizedFileURL, backupFolder.standardizedFileURL)
    }
}
