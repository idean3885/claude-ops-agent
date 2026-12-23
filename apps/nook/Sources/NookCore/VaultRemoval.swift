import Foundation

/// Secrets 를 삭제할 때 지울 것 (docs/removal-policy.md, #1565). 금고 · 설정 · 꺼내 둔 파일 키, 그리고 사람이 고르면 백업이다.
public struct VaultRemoval {
    static let files = ["vault.nook", "settings.json", "password-rules.json", "remaining-originals.json", "usage.log"]

    private let support: URL
    private let defaultFolder: URL
    private let keyFiles: RunKeyFiles
    /// 이 금고의 백업. 사본 이름은 금고마다 달라, 같은 폴더에 있는 다른 파일이나 다른 금고의 사본은 들어가지 않는다.
    public let backups: [URL]
    /// 정해 둔 백업 폴더가 지금 없다(빠진 외장 디스크). 그 안의 사본은 볼 수도 지울 수도 없다.
    public let missingFolder: URL?

    public init(support: URL = VaultFile.defaultURL.deletingLastPathComponent(), defaultFolder: URL = NookSettings.defaultBackupFolder,
                keyFiles: RunKeyFiles = RunKeyFiles()) {
        self.support = support
        self.defaultFolder = defaultFolder
        self.keyFiles = keyFiles
        let chosen = NookSettings.load(from: support.appendingPathComponent("settings.json")).backupFolder
        missingFolder = chosen.flatMap { Self.exists($0) ? nil : $0 }
        // 폴더를 바꾸면 이전 폴더의 사본은 남는다. 기본 폴더는 언제나 아는 자리라 함께 본다.
        var folders = [defaultFolder]
        if let chosen, chosen.standardizedFileURL.path != defaultFolder.standardizedFileURL.path { folders.insert(chosen, at: 0) }
        let name = (try? Data(contentsOf: support.appendingPathComponent("vault.nook"))).flatMap(VaultBackup.fileName(for:))
        backups = name.map { name in folders.map { $0.appendingPathComponent(name) }.filter(Self.exists) } ?? []
    }

    /// 금고를 마지막에 지운다. 앞에서 실패하면 금고가 남아 다시 삭제할 수 있다. 백업 이름도 금고에서 나온다.
    public func remove(deletingBackups: Bool) throws {
        if deletingBackups {
            for backup in backups { try Self.remove(backup) }
            removeDefaultFolderIfEmpty()
        }
        keyFiles.removeLeftovers()
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: support.path)) ?? [])
            .filter { $0.hasPrefix(".vault.nook.") && $0.hasSuffix(".tmp") }
        for copy in VaultMigrationCopy.all(beside: support.appendingPathComponent("vault.nook")) { try Self.remove(copy) }
        for name in leftovers + Self.files.reversed() { try Self.remove(support.appendingPathComponent(name)) }
    }

    /// 기본 폴더는 앱이 만든 것이라 비면 지운다. 사람이 고른 폴더는 비어도 두고 간다.
    private func removeDefaultFolderIfEmpty() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: defaultFolder.path),
              names.allSatisfy({ $0 == ".DS_Store" }) else { return }
        try? FileManager.default.removeItem(at: defaultFolder)
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private static func remove(_ url: URL) throws {
        if exists(url) { try FileManager.default.removeItem(at: url) }
    }
}
