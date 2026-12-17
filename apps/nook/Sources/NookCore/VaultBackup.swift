import CryptoKit
import Foundation

/// 금고 파일 사본 (docs/design/secrets.md 「흐름」 백업). 금고 파일이 바뀔 때마다 백업 폴더에 같은 암호문을 둔다.
/// 사본은 복구 코드 없이 열리지 않는다. 복사 실패는 저장을 되돌리지 않고 결과로만 알린다.
public final class VaultBackup {
    public enum Outcome: Equatable {
        case copied
        /// 백업 폴더를 정하지 않았다.
        case notConfigured
        /// 폴더가 없거나 쓰지 못했다. errno 만 담는다.
        case failed(Int32)
    }

    private let folder: () -> URL?
    private let defaultFolder: URL

    /// folder 는 복사할 때마다 다시 읽는다. 설정을 바꾸면 다음 저장부터 새 폴더로 간다.
    /// defaultFolder 는 앱이 정한 기본 백업 폴더다. 이 폴더만 없으면 만든다.
    public init(defaultFolder: URL = NookSettings.defaultBackupFolder, folder: @escaping () -> URL?) {
        self.defaultFolder = defaultFolder
        self.folder = folder
    }

    /// 폴더 안의 사본(이름은 fileName(for:))을 임시 파일 → 이름 바꾸기로 바꿔 끼운다.
    /// 기본 폴더는 없으면 0700 으로 만든다. 사람이 고른 폴더는 만들지 않는다(빠진 외장 디스크 자리에 새로 만들지 않게).
    public func copy(_ data: Data) -> Outcome {
        guard let folder = folder() else { return .notConfigured }
        guard let name = Self.fileName(for: data) else { return .failed(EINVAL) }
        if Self.samePath(folder, defaultFolder), !FileManager.default.fileExists(atPath: folder.path) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                return .failed(EIO)
            }
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failed(ENOENT)
        }
        do {
            try VaultFile.writeAtomically(data, to: folder.appendingPathComponent(name))
            return .copied
        } catch VaultFile.Failure.writeFailed(let code) {
            return .failed(code)
        } catch {
            return .failed(EIO)
        }
    }

    static let nameLength = 16
    private static let nameLabel = Data("nook backup name v1".utf8)

    /// 사본 이름. 금고마다 고정이고 용도가 드러나지 않는다(이름으로 금고 사본을 찾기 어렵게).
    /// 머리의 복구 코드 자리(솔트 · 봉인한 마스터 키)를 SHA-256 으로 해시한 hex 앞 16자이고 확장자가 없다.
    /// 복구 코드 자리는 금고를 만들 때 한 번 정해지고 지문 변경 · 새 기기 복원에서도 그대로라(KeySlots.replacingEnclave)
    /// 같은 금고는 늘 같은 이름으로 덮어쓰고, 솔트가 금고마다 무작위라 금고가 다르면 이름이 다르다.
    /// 금고 파일이 아니거나 복구 코드 자리가 없으면 nil 이다.
    public static func fileName(for vaultFile: Data) -> String? {
        guard let header = try? VaultHeader.split(vaultFile).header,
              let slot = header.wrappedKeys.first(where: { $0.kind == KeySlots.recoveryKind }) else { return nil }
        let digest = SHA256.hash(data: nameLabel + slot.data)
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(nameLength))
    }

    private static func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.resolvingSymlinksInPath().path == rhs.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// 앱 설정 파일. 값(아이디 · 암호 · 키 · 코드)은 담지 않고 백업 폴더 경로만 담는다.
public struct NookSettings: Equatable, Codable {
    public var backupFolderPath: String?

    public init(backupFolderPath: String? = nil) {
        self.backupFolderPath = backupFolderPath
    }

    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Nook/settings.json")
    }

    /// 기본 백업 폴더. 복구할 때 사람이 찾을 수 있게 보이는 이름을 쓴다.
    public static var defaultBackupFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/Nook 백업", isDirectory: true)
    }

    public var backupFolder: URL? {
        backupFolderPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// 파일이 없거나 읽지 못하면 빈 설정(백업 폴더 없음)이다.
    public static func load(from url: URL = fileURL) -> NookSettings {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(NookSettings.self, from: data) else { return NookSettings() }
        return settings
    }

    public func save(to url: URL = NookSettings.fileURL) throws {
        try VaultFile.writeAtomically(try JSONEncoder().encode(self), to: url)
    }

    /// 백업을 기본으로 켠다 (#1473). 금고가 있고 설정에 백업 폴더가 없으면 기본 폴더로 정해 저장하고 지금 금고를 바로 복사한다.
    /// 금고를 만들거나 연 뒤(앱 시작 포함) 부른다. 폴더가 이미 있으면 아무것도 하지 않고 nil 이다.
    @discardableResult
    public static func enableDefaultBackup(for vault: VaultFile, settingsURL: URL = fileURL,
                                           defaultFolder: URL = defaultBackupFolder) throws -> VaultBackup.Outcome? {
        guard vault.exists, load(from: settingsURL).backupFolderPath == nil else { return nil }
        try NookSettings(backupFolderPath: defaultFolder.path).save(to: settingsURL)
        return try vault.backUpNow()
    }
}
