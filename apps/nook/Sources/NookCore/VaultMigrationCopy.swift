import Foundation

/// 스키마를 바꾸기 직전의 금고 파일 사본 (docs/design/migrations/vault-v4.md, #1571). 금고 옆에 `vault.v3.nook` 처럼 둔다.
/// 자동 백업은 저장할 때마다 같은 이름으로 덮어써, 새 스키마로 저장하는 순간 이전 스키마의 사본이 남지 않는다.
/// 바꾸거나 지운 암호도 암호화된 채 들어 있어 30일 뒤 지운다.
public enum VaultMigrationCopy {
    public static let retention: TimeInterval = 30 * 24 * 60 * 60

    static func url(version: Int, beside vault: URL) -> URL {
        vault.deletingPathExtension().appendingPathExtension("v\(version)").appendingPathExtension(vault.pathExtension)
    }

    /// 있는 사본을 모두. 지금 스키마 버전보다 낮은 것만이다.
    static func all(beside vault: URL) -> [URL] {
        (LegacyVault.formatVersion..<VaultContents.currentFormatVersion).map { url(version: $0, beside: vault) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 사본을 쓴다. 실패하면 부른 쪽이 금고를 저장하지 않는다.
    static func keep(_ file: Data, version: Int, beside vault: URL) throws {
        do {
            try VaultFile.writeAtomically(file, to: url(version: version, beside: vault))
        } catch {
            throw VaultFile.Failure.migrationCopyFailed
        }
    }

    /// 만든 지 30일이 지난 사본을 지운다. 지우지 못하면 다음에 다시 본다.
    public static func removeExpired(beside vault: URL, at now: Date) {
        for copy in all(beside: vault) {
            guard let made = (try? copy.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(made) >= retention else { continue }
            try? FileManager.default.removeItem(at: copy)
        }
    }
}
