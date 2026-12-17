import Foundation

/// 업데이트 작업 요청 (ADR-0053 「업데이트는 launchd 작업으로 실행한다」, #1470).
/// 앱은 이 요청을 트리거 파일에 쓰기만 한다. launchd 가 그 파일의 변경을 보고 업데이트 작업을 띄운다.
/// 요청 시각 · 릴리즈 태그 · 버전만 담는다. 받을 곳은 작업에 고정되어 있어, 요청을 바꿔 써도 공개된 릴리즈만 설치된다.
public struct UpdateRequest: Equatable, Codable {
    public let requestedAt: Date
    public let tag: String
    public let version: String

    public init(requestedAt: Date, release: PublishedRelease) {
        self.requestedAt = requestedAt
        tag = release.tag
        version = release.version.description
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

/// 업데이트 작업이 보는 트리거 파일.
public struct UpdateTrigger {
    public let url: URL

    public init(url: URL = UpdateJobFiles.supportFolder.appendingPathComponent("update-request")) {
        self.url = url
    }

    /// 설치된 것보다 높은 버전일 때만, 임시 파일에 쓰고 이름을 바꿔(원자적) 작업을 깨운다. 높지 않으면 아무것도 쓰지 않고 nil 이다.
    public func submit(_ release: PublishedRelease, installed: String?, now: Date) throws -> UpdateRequest? {
        guard AppUpdate.offer(installed: installed, available: release.version.description) != nil else { return nil }
        let request = UpdateRequest(requestedAt: now, release: release)
        try AtomicFile.write(try request.encoded(), to: url)
        return request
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
    /// 실패 사유 코드(bad-request · download-failed · version-mismatch · app-mismatch · not-newer · install-failed · apps-failed · setup-failed · interrupted).
    public let reason: String?

    /// 사람에게 보일 실패 사유. apps-failed · setup-failed 는 Nook 이 새 버전이 된 뒤의 실패이고, 나머지는 쓰던 앱이 그대로다.
    public var reasonText: String {
        switch reason {
        case "download-failed": return "새 버전을 받지 못했습니다. 인터넷 연결을 확인한 뒤 다시 누르세요"
        case "app-mismatch": return "받은 앱이 원본과 달라 설치하지 않았습니다. 잠시 뒤 다시 누르세요"
        case "not-newer": return "이미 최신 버전입니다"
        case "install-failed": return "설치하지 못했습니다. 서명 확인에서 「허용」을 누르지 않았으면 다시 누르세요"
        case "apps-failed": return "Nook 은 새 버전이 되었지만 안의 앱을 바꾸지 못했습니다. 홈에서 그 앱을 제거한 뒤 다시 설치하세요"
        case "setup-failed": return "Nook 은 새 버전이 되었지만 설치를 마무리하지 못했습니다. 안내 문서의 설치 명령을 한 번 실행하세요"
        case "interrupted": return "중간에 끊겼습니다. 다시 누르세요"
        default: return "새 버전을 확인하지 못했습니다. 다시 누르세요"
        }
    }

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

/// 업데이트 작업이 지금 하는 일. 서명 확인을 기다리는 동안이 길어, 바뀌는 것이 보이지 않으면 멈춘 것으로 보인다.
public enum UpdateStage: String, CaseIterable {
    case downloading
    case signing
    case installing

    public var text: String {
        switch self {
        case .downloading: return "새 버전을 받는 중"
        case .signing: return "서명 확인이 뜨면 맥 암호를 넣고 「허용」을 누르세요"
        case .installing: return "설치하고 다시 시작하는 중"
        }
    }
}

/// 진행 중임을 보이는 점. 1개부터 5개까지 늘었다가 다시 1개가 된다.
public enum ProgressDots {
    public static let longest = 5
    public static let interval: TimeInterval = 0.4

    public static func text(at time: Date) -> String {
        let step = Int((time.timeIntervalSinceReferenceDate / interval).rounded(.down))
        return String(repeating: ".", count: (step % longest + longest) % longest + 1)
    }
}

/// 요청을 쓴 뒤(또는 진행 중에 다시 켜진 뒤) 결과를 기다리는 동안. 작업이 뜨지 않거나 맥이 꺼져 끊기면 결과가 오지 않으므로 기다림을 끝낼 때를 정한다.
/// 끝내지 않으면 진행 문구가 남고 업데이트 버튼이 다시 나오지 않는다.
public struct UpdateWait: Equatable {
    /// 작업이 떠서 running 을 쓰기까지 넉넉한 시간.
    static let startLimit: TimeInterval = 60
    /// 이 앱이 쓴 요청의 이름. 다시 켜진 앱은 모르므로 nil 이고, 그때는 상태 파일의 것을 따른다.
    let request: String?
    let since: Date

    public init(request: String?, since: Date) {
        self.request = request
        self.since = since
    }

    /// 이 요청의 결과인가. 상태 파일이 아직 이전 요청을 가리키면 작업이 시작되기 전이다.
    public func matches(_ status: UpdateStatus) -> Bool { request == nil || status.request == request }

    public func isLost(_ progress: UpdateWatch.Progress, now: Date) -> Bool {
        switch progress {
        case .running: return false
        case .finished(let status) where matches(status): return false
        case .none, .finished: return now.timeIntervalSince(since) >= Self.startLimit
        }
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
    private let stageURL: URL
    /// 맥이 꺼져 작업이 끝을 적지 못하면 running 이 남는다. 이보다 오래된 것은 없던 일로 본다. 그대로 믿으면 업데이트 버튼이 다시 나오지 않는다.
    static let longestRun: TimeInterval = 30 * 60

    public init(statusURL: URL = UpdateJobFiles.supportFolder.appendingPathComponent("update-status.json"),
                notifiedURL: URL = UpdateJobFiles.supportFolder.appendingPathComponent("update-notified"),
                stageURL: URL = UpdateJobFiles.supportFolder.appendingPathComponent("update-stage")) {
        self.statusURL = statusURL
        self.notifiedURL = notifiedURL
        self.stageURL = stageURL
    }

    /// 지금 하는 일. 작업이 막 떴거나 모르는 값이면 nil 이다.
    public var stage: UpdateStage? {
        (try? String(contentsOf: stageURL, encoding: .utf8)).flatMap { UpdateStage(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// 상태를 읽는다. 끝난 결과가 아직 알리지 않은 것이면 알린 표시를 먼저 남기고 toNotify 로 돌려준다.
    public func poll(now: Date = Date()) -> (progress: Progress, toNotify: UpdateStatus?) {
        guard let status = UpdateStatus.load(from: statusURL) else { return (.none, nil) }
        if status.state == .running {
            guard let began = ISO8601DateFormatter().date(from: status.at), now.timeIntervalSince(began) < Self.longestRun else { return (.none, nil) }
            return (.running(status), nil)
        }
        let mark = Data((status.request + "\n").utf8)
        guard (try? Data(contentsOf: notifiedURL)) != mark else { return (.finished(status), nil) }
        do {
            try AtomicFile.write(mark, to: notifiedURL)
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
