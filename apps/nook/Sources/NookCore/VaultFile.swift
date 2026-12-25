import CryptoKit
import Foundation

/// 금고 파일을 여는 대칭 키(32바이트)를 주는 자리 (ADR-0053 「도메인」 마스터 키).
/// 앱은 승인 윈도우(VaultLock)가 머리의 보안 칩 자리를 지문으로 풀고, 테스트는 메모리 안 키를 쓴다.
public protocol MasterKeySource: AnyObject {
    /// 금고 머리의 감싼 키 자리로 마스터 키를 푼다.
    func masterKey(for header: VaultHeader) throws -> SymmetricKey
}

/// 금고 파일 머리. 매직 · 형식 버전 · 감싼 마스터 키 자리들이다.
/// 바이트 배치: 매직 8 | 형식 버전 UInt16 BE | 자리 수 UInt8 | 자리마다 (종류 UInt8 | 길이 UInt32 BE | 바이트).
/// 머리 전체를 본문 봉인의 추가 인증 데이터로 걸어, 머리를 바꾸면 본문이 열리지 않는다.
public struct VaultHeader: Equatable {
    public static let magic = Data("NOOKVLT\u{0}".utf8)
    public static let currentFormatVersion: UInt16 = 1

    public let formatVersion: UInt16
    /// 감싼 마스터 키 자리. 보안 칩 자리와 복구 코드 자리 둘이다(KeySlots).
    public let wrappedKeys: [WrappedKey]

    public struct WrappedKey: Equatable {
        public let kind: UInt8
        public let data: Data

        public init(kind: UInt8, data: Data) {
            self.kind = kind
            self.data = data
        }
    }

    public init(formatVersion: UInt16 = VaultHeader.currentFormatVersion, wrappedKeys: [WrappedKey] = []) {
        self.formatVersion = formatVersion
        self.wrappedKeys = wrappedKeys
    }

    public func encoded() -> Data {
        var data = Self.magic
        data.append(contentsOf: [UInt8(formatVersion >> 8), UInt8(formatVersion & 0xff), UInt8(wrappedKeys.count)])
        for key in wrappedKeys {
            data.append(key.kind)
            let length = UInt32(key.data.count)
            data.append(contentsOf: [24, 16, 8, 0].map { UInt8((length >> $0) & 0xff) })
            data.append(key.data)
        }
        return data
    }

    /// 머리를 읽고 머리 바이트와 나머지(봉인 본문)를 돌려준다.
    static func split(_ file: Data) throws -> (header: VaultHeader, headerBytes: Data, body: Data) {
        let bytes = [UInt8](file)
        var cursor = 0
        func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, bytes.count - cursor >= count else { throw VaultFile.Failure.notVault }
            defer { cursor += count }
            return bytes[cursor..<cursor + count]
        }
        guard Data(try take(magic.count)) == magic else { throw VaultFile.Failure.notVault }
        let version = try take(2).reduce(UInt16(0)) { $0 << 8 | UInt16($1) }
        guard version == currentFormatVersion else { throw VaultFile.Failure.unsupportedVersion }
        let slotCount = Int(try take(1).first!)
        var wrappedKeys: [WrappedKey] = []
        for _ in 0..<slotCount {
            let kind = try take(1).first!
            let length = try take(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            wrappedKeys.append(WrappedKey(kind: kind, data: Data(try take(Int(length)))))
        }
        return (VaultHeader(formatVersion: version, wrappedKeys: wrappedKeys), Data(bytes[0..<cursor]), Data(bytes[cursor...]))
    }
}

/// 금고 파일 하나 (ADR-0053 「도메인」 금고 파일). 모든 항목의 원천이고 마스터 키로 AES-GCM 암호화한다.
/// 쓰기는 같은 디렉토리의 임시 파일(권한 0600)에 다 쓴 뒤 이름을 바꾼다. 중간에 멈춰도 이전 파일이 온전히 남는다.
public final class VaultFile {
    public enum Failure: Error, Equatable {
        /// 매직이 다르거나 머리가 잘렸다.
        case notVault
        case unsupportedVersion
        /// 스키마를 바꾸기 전 사본을 만들지 못했다. 금고 파일은 그대로다.
        case migrationCopyFailed
        /// 키가 다르거나 내용이 바뀌어 봉인이 열리지 않는다.
        case unreadable
        /// 임시 파일 쓰기 · 이름 바꾸기 실패. errno 만 담는다.
        case writeFailed(Int32)
        /// 금고가 아직 없다. 처음 설정(복구 코드를 보이는 단계)을 거쳐야 만든다.
        case notSetUp
        /// 금고가 이미 있다. 새 금고 · 백업 복구로 지금 금고를 덮어쓰지 않는다.
        case alreadyExists
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Nook/vault.nook")
    }

    public let url: URL
    private let keySource: MasterKeySource
    private let backup: VaultBackup?
    /// 마지막 쓰기의 백업 결과. 백업을 두지 않았거나 아직 쓰지 않았으면 nil 이다.
    public private(set) var lastBackup: VaultBackup.Outcome?

    public init(url: URL = VaultFile.defaultURL, keySource: MasterKeySource, backup: VaultBackup? = nil) {
        self.url = url
        self.keySource = keySource
        self.backup = backup
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// 파일이 없으면 빈 금고다. 키는 파일이 있을 때만 꺼낸다.
    public func load() throws -> VaultContents {
        guard exists else { return .empty }
        let file = try Data(contentsOf: url)
        return try Self.open(file, key: try keySource.masterKey(for: try VaultHeader.split(file).header))
    }

    public func save(_ contents: VaultContents) throws {
        try update { $0 = contents }
    }

    /// 읽고 바꾸고 쓴다. 머리(감싼 키 자리)는 그대로 둔다. 바꾸는 중 실패하면 쓰지 않는다.
    /// 금고가 없으면 쓰지 않는다. 키를 여기서 새로 만들면 복구 코드를 보이지 않은 금고가 생긴다.
    @discardableResult
    public func update<Result>(_ change: (inout VaultContents) throws -> Result) throws -> Result {
        guard exists else { throw Failure.notSetUp }
        let file = try Data(contentsOf: url)
        let header = try VaultHeader.split(file).header
        let key = try keySource.masterKey(for: header)
        var (contents, version) = try Self.openVersioned(file, key: key)
        let result = try change(&contents)
        try keepBeforeMigration(file, version: version)
        try write(try Self.seal(contents, header: header, key: key))
        return result
    }

    /// 이전 스키마로 저장된 금고를 지금 스키마로 바로 저장한다 (#1576). 옮겼으면 true 다.
    /// 삭제 예정이 지났는지는 옮기는 시각으로 잰다. 미루면 처음에 남은 항목이 다음에 열 때 말없이 사라진다.
    @discardableResult
    public func persistMigration() throws -> Bool {
        guard exists else { return false }
        let file = try Data(contentsOf: url)
        let version = try Self.openVersioned(file, key: try keySource.masterKey(for: try VaultHeader.split(file).header)).version
        guard version < VaultContents.currentFormatVersion else { return false }
        try update { _ in }
        return true
    }

    /// 처음 설정: 새 머리와 마스터 키로 빈 금고를 쓴다.
    public func create(header: VaultHeader, key: SymmetricKey) throws {
        guard !exists else { throw Failure.alreadyExists }
        try write(try Self.seal(.empty, header: header, key: key))
    }

    /// 다시 감싸기: source(지금 금고 또는 백업 사본)를 key 로 열어 새 머리로 봉인해 이 자리에 쓴다.
    /// 머리가 본문의 추가 인증 데이터라 머리만 바꿔 끼울 수 없고 본문을 다시 봉인한다.
    public func rewrite(from source: Data, header: VaultHeader, key: SymmetricKey) throws {
        let (contents, version) = try Self.openVersioned(source, key: key)
        let sealed = try Self.seal(contents, header: header, key: key)
        try keepBeforeMigration(source, version: version)
        try write(sealed)
    }

    /// 이전 스키마로 저장된 파일을 지금 스키마로 덮어쓰기 직전에 사본을 둔다. 사본을 만들지 못하면 저장하지 않는다.
    private func keepBeforeMigration(_ file: Data, version: Int) throws {
        guard version < VaultContents.currentFormatVersion else { return }
        try VaultMigrationCopy.keep(file, version: version, beside: url)
    }

    /// 지금 파일의 머리. 지문 확인(VaultLock.confirm)이 감싼 키 자리를 푼다. 키를 꺼내지 않는다.
    public func readHeader() throws -> VaultHeader {
        try VaultHeader.split(try read()).header
    }

    /// 지금 파일 바이트(암호문). 복구 · 즉시 백업이 쓴다. 키를 꺼내지 않는다.
    public func read() throws -> Data {
        guard exists else { throw Failure.notSetUp }
        return try Data(contentsOf: url)
    }

    /// 백업 폴더를 정한 직후 지금 금고를 바로 복사한다. 암호문을 그대로 옮겨 지문을 묻지 않는다.
    @discardableResult
    public func backUpNow() throws -> VaultBackup.Outcome? {
        let file = try read()
        lastBackup = backup?.copy(file)
        return lastBackup
    }

    /// 금고 쓰기가 성공할 때마다 백업 폴더로 복사한다. 복사 실패는 저장을 되돌리지 않는다.
    private func write(_ data: Data) throws {
        try Self.writeAtomically(data, to: url)
        lastBackup = backup?.copy(data)
    }

    public static func seal(_ contents: VaultContents, header: VaultHeader, key: SymmetricKey) throws -> Data {
        let headerBytes = header.encoded()
        let body = try JSONEncoder().encode(contents)
        guard let sealed = try AES.GCM.seal(body, using: key, authenticating: headerBytes).combined else {
            throw Failure.unreadable
        }
        return headerBytes + sealed
    }

    public static func open(_ file: Data, key: SymmetricKey) throws -> VaultContents {
        try openVersioned(file, key: key).contents
    }

    /// 지금 스키마로 변환한 본문과, 파일에 저장돼 있던 스키마 버전.
    static func openVersioned(_ file: Data, key: SymmetricKey) throws -> (contents: VaultContents, version: Int) {
        let (_, headerBytes, body) = try VaultHeader.split(file)
        let plain: Data
        do {
            plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: body), using: key, authenticating: headerBytes)
        } catch {
            throw Failure.unreadable
        }
        let contents = try JSONDecoder().decode(VaultContents.self, from: plain)
        guard contents.formatVersion == VaultContents.currentFormatVersion else { throw Failure.unsupportedVersion }
        return (contents, try JSONDecoder().decode(StoredVersion.self, from: plain).formatVersion)
    }

    private struct StoredVersion: Decodable { let formatVersion: Int }

    /// 임시 파일을 0600 으로 만들어 다 쓰고 디스크에 내린 뒤 rename 으로 바꾼다. 디렉토리가 없으면 0700 으로 만든다.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw Failure.writeFailed(errno) }
        var written = 0
        let writeError: Int32? = data.withUnsafeBytes { buffer in
            while written < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress! + written, buffer.count - written)
                if count < 0 { return errno }
                written += count
            }
            return fsync(descriptor) == 0 ? nil : errno
        }
        Darwin.close(descriptor)
        if let writeError {
            unlink(temporary.path)
            throw Failure.writeFailed(writeError)
        }
        guard Darwin.rename(temporary.path, url.path) == 0 else {
            let renameError = errno
            unlink(temporary.path)
            throw Failure.writeFailed(renameError)
        }
    }
}
