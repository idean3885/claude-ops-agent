import Foundation

/// 공개된 릴리즈 하나. 태그는 ops-agent 의 번호이고, version 은 그 태그에 든 Nook 의 번호다.
public struct PublishedRelease: Equatable {
    public let tag: String
    public let version: AppVersion

    public init?(tag: String, version: AppVersion) {
        guard ReleaseCheck.isTag(tag) else { return nil }
        self.tag = tag
        self.version = version
    }
}

/// 공개된 최신 버전 확인. 한 시간마다, 그리고 홈을 열 때마다 릴리즈 번호와 그 릴리즈의 앱 버전만 인증 없이 받고, 아무것도 보내지 않는다.
public enum ReleaseCheck {
    static let repository = "idean3885/claude-ops-agent"
    /// 켜져 있는 동안의 간격.
    public static let interval: TimeInterval = 60 * 60
    /// 사람이 홈을 열었을 때는 이만큼만 지났어도 다시 본다. 여닫을 때마다 묻지 않을 만큼만 둔다.
    /// 확인 직후 나온 릴리즈가 홈에 늦게 보이지 않게 짧다. 확인 한 번은 작은 요청 둘이다 (#1558).
    public static let intervalOnOpen: TimeInterval = 60
    /// 때가 됐는지 보는 간격. interval 과 같게 두면 확인이 끝난 시각이 조금 늦어 한 번씩 건너뛴다.
    public static let tick: TimeInterval = 5 * 60
    private static let longest = 32

    /// 최신 릴리즈 화면으로 넘겨 주는 주소. 넘어간 주소의 끝이 태그다. API 는 같은 회선을 쓰는 사람들의 호출 수를 합쳐 막으므로 쓰지 않는다.
    public static let latestURL = URL(string: "https://github.com/\(repository)/releases/latest")!

    /// 넘어간 주소에서 태그를 읽는다. 이 레포의 릴리즈 주소가 아니면 nil 이다.
    public static func tag(redirectedTo url: URL?) -> String? {
        guard let url, url.scheme == "https", url.host == "github.com" else { return nil }
        let prefix = "/\(repository)/releases/tag/"
        guard url.path.hasPrefix(prefix) else { return nil }
        let tag = String(url.path.dropFirst(prefix.count))
        return isTag(tag) ? tag : nil
    }

    static func isTag(_ text: String) -> Bool {
        guard text.hasPrefix("v"), let version = AppVersion(String(text.dropFirst())) else { return false }
        return text == "v\(version.description)"
    }

    /// 그 릴리즈에 든 앱 버전 파일.
    public static func versionURL(tag: String) -> URL? {
        guard isTag(tag) else { return nil }
        return URL(string: "https://raw.githubusercontent.com/\(repository)/\(tag)/apps/nook/VERSION")
    }

    /// 마지막 확인에서 interval 이 지났는가. 시계를 앞으로 돌려 마지막 확인이 미래가 되었으면 다시 받는다.
    public static func isDue(last: Date?, now: Date, after interval: TimeInterval = interval) -> Bool {
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= interval
    }

    /// 버전 번호가 아닌 응답(안내 화면 · 오류)은 nil 이다.
    public static func parse(_ data: Data) -> AppVersion? {
        guard data.count <= longest else { return nil }
        return String(data: data, encoding: .utf8).flatMap(AppVersion.init)
    }
}
