import Foundation

/// 업데이트 작업 요청 (ADR-0053 「업데이트는 launchd 작업으로 실행한다」, #1470).
/// 앱은 원본 대조를 통과한 뒤 이 요청을 트리거 파일에 쓰기만 한다. launchd 가 그 파일의 변경을 보고 업데이트 작업을 띄운다.
/// 요청 시각 · 대상 소스 경로 · 버전만 담고 값은 담지 않는다. 요청 시각이 그 요청의 결과를 가리키는 이름이다.
public struct UpdateRequest: Equatable, Codable {
    public let requestedAt: Date
    public let source: String
    public let version: String

    public init(requestedAt: Date, source: String, version: AppVersion) {
        self.requestedAt = requestedAt
        self.source = source
        self.version = version.description
    }

    /// 상태 파일의 request 와 같은 모양(초 단위 UTC)이다. 업데이트 스크립트가 이 문자열을 그대로 옮긴다.
    public var id: String { UpdateJobFiles.timestamp(requestedAt) }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(UpdateJobFiles.timestamp(date))
        }
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// 업데이트 작업이 보는 트리거 파일. 원본 대조가 matches 일 때만 요청을 쓴다.
public struct UpdateTrigger {
    public enum Submission: Equatable {
        case requested(UpdateRequest)
        case sourceDiffers(SourceComparison)
    }

    public let url: URL

    public init(url: URL = UpdateJobFiles.supportFolder.appendingPathComponent("update-request")) {
        self.url = url
    }

    /// 대조가 맞지 않으면 파일을 건드리지 않는다. 맞으면 임시 파일에 쓰고 이름을 바꿔(원자적) 작업을 깨운다.
    public func submit(comparison: SourceComparison, source: String, version: AppVersion, now: Date) throws -> Submission {
        guard comparison == .matches else { return .sourceDiffers(comparison) }
        let request = UpdateRequest(requestedAt: now, source: source, version: version)
        try VaultFile.writeAtomically(try request.encoded(), to: url)
        return .requested(request)
    }
}

/// 업데이트 스크립트가 쓰는 상태 파일 한 장. 앱은 읽기만 한다.
public struct UpdateStatus: Equatable, Codable {
    public enum State: String, Codable {
        case running
        case succeeded
        case failed
    }

    public let state: State
    /// 요청 시각(UpdateRequest.id). 요청을 읽지 못하면 "unknown".
    public let request: String
    /// 이 상태를 쓴 시각(초 단위 UTC).
    public let at: String
    public let log: String
    public let version: String?
    public let exitCode: Int?
    /// 실패 사유 코드(bad-request · outside-plugin-cache · install-failed · interrupted).
    public let reason: String?

    public init(state: State, request: String, at: String, log: String, version: String? = nil,
                exitCode: Int? = nil, reason: String? = nil) {
        self.state = state
        self.request = request
        self.at = at
        self.log = log
        self.version = version
        self.exitCode = exitCode
        self.reason = reason
    }

    /// 파일이 없거나 모양이 다르면 nil 이다(업데이트한 적 없음과 같게 본다).
    public static func load(from url: URL) -> UpdateStatus? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(UpdateStatus.self, from: data)
    }
}

/// 팝오버에 보일 업데이트 진행과, 시스템 알림으로 보낼 결과. 한 결과는 앱을 다시 띄워도 한 번만 알린다.
public final class UpdateWatch {
    public enum Progress: Equatable {
        case none
        case running(UpdateStatus)
        case finished(UpdateStatus)
    }

    public let statusURL: URL
    /// 마지막으로 알린 결과의 요청 시각. 앱이 다시 떠도 같은 결과를 다시 알리지 않게 파일에 둔다.
    public let notifiedURL: URL

    public init(statusURL: URL = UpdateJobFiles.supportFolder.appendingPathComponent("update-status.json"),
                notifiedURL: URL = UpdateJobFiles.supportFolder.appendingPathComponent("update-notified")) {
        self.statusURL = statusURL
        self.notifiedURL = notifiedURL
    }

    /// 상태를 읽는다. 끝난 결과가 아직 알리지 않은 것이면 알린 표시를 먼저 남기고 toNotify 로 돌려준다.
    public func poll() -> (progress: Progress, toNotify: UpdateStatus?) {
        guard let status = UpdateStatus.load(from: statusURL) else { return (.none, nil) }
        guard status.state != .running else { return (.running(status), nil) }
        let mark = Data((status.request + "\n").utf8)
        guard (try? Data(contentsOf: notifiedURL)) != mark else { return (.finished(status), nil) }
        do {
            try VaultFile.writeAtomically(mark, to: notifiedURL)
        } catch {
            return (.finished(status), nil)
        }
        return (.finished(status), status)
    }
}

public enum UpdateJobFiles {
    public static var supportFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Nook")
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
