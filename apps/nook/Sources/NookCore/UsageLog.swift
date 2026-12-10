import Foundation

/// 에이전트 사용 기록 한 줄 (ADR-0053 「결정과 근거」 사용 기록, #1468). 값은 담지 않는다.
/// 항목은 「환경/이름」(찾지 못한 요청은 에이전트가 보낸 이름), 명령은 실행 파일 경로(찾지 못하면 보낸 이름)다. 인자는 담지 않는다.
public struct UsageEntry: Equatable, Codable {
    public enum Decision: String, Codable {
        case allowed
        case denied
    }

    /// 조회 실행이 아닌 요청 (#1483). 조회 실행은 nil 이라 이전 기록 줄과 같다.
    public enum Action: String, Codable {
        /// nook run --write. 사람이 켠 쓰기 위임으로 실행했다.
        case write
        /// nook list. 항목 목록을 봤다. 항목 자리는 「*」, 명령 자리는 「list」다.
        case list
    }

    public let time: Date
    public let item: String
    public let command: String
    public let decision: Decision
    /// 거부 사유 코드. 허용이면 nil.
    public let reason: String?
    /// 명령의 종료 코드. 거부 · 실행 시작 알림이면 nil.
    public let exitCode: Int32?
    public let callerPID: Int32
    public let action: Action?

    public init(time: Date, item: String, command: String, decision: Decision, reason: String? = nil,
                exitCode: Int32? = nil, callerPID: Int32, action: Action? = nil) {
        self.time = time
        self.item = item
        self.command = command
        self.decision = decision
        self.reason = reason
        self.exitCode = exitCode
        self.callerPID = callerPID
        self.action = action
    }

    /// JSON 한 줄. 키 순서를 고정한다.
    public func jsonLine() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(self)
        line.append(0x0a)
        return line
    }
}

/// 사용 기록 파일. 한 줄에 하나씩 덧붙인다. 권한 0600, 폴더가 없으면 0700 으로 만든다.
public final class UsageLogFile {
    public enum Failure: Error, Equatable {
        case writeFailed(Int32)
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Nook/usage.log")
    }

    public let url: URL

    public init(url: URL = UsageLogFile.defaultURL) {
        self.url = url
    }

    public func append(_ entry: UsageEntry) throws {
        let line = try entry.jsonLine()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard descriptor >= 0 else { throw Failure.writeFailed(errno) }
        defer { Darwin.close(descriptor) }
        let failure: Int32? = line.withUnsafeBytes { buffer in
            Darwin.write(descriptor, buffer.baseAddress!, buffer.count) == buffer.count ? nil : errno
        }
        if let failure { throw Failure.writeFailed(failure) }
    }
}
