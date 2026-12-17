import Darwin
import Foundation
import NookModules

/// 플러그인 설치본으로 앱을 업데이트한다 (#1389, ADR-0051 「앱 버전은 VERSION 하나로, 롤포워드로 올린다」).
/// 업데이트는 설치 명령(install.sh)을 다시 실행하는 것이고, 같은 인증서로 다시 빌드해 권한이 유지된다.
/// 설치본 소스를 릴리스 태그의 트리와 대조하고, 맞을 때만 트리거 파일에 요청을 써서 업데이트 작업을 깨운다 (#1470).
/// 업데이트 작업은 launchd 가 띄우므로 이 앱의 자식이 아니다.
/// 앱은 설치 명령 · 터미널을 직접 띄우지 않는다. 진행과 결과는 작업이 쓰는 상태 파일로 본다(UpdateWatch).
enum AppUpdater {
    enum Outcome {
        case started(UpdateRequest)
        case sourceDiffers
        case releaseUnverified
        case requestFailed
    }

    /// 설치된 앱의 버전. 빌드가 VERSION 을 번들 정보에 넣는다.
    static var installedVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private static var sourceLink: String { NSHomeDirectory() + "/.claude/ops-agent/current/" + ReleaseSource.appPath }
    private static var pluginCache: String { NSHomeDirectory() + "/.claude/plugins/cache" }
    private static let releaseTimeout: TimeInterval = 10

    /// 설치본이 더 높을 때만 값이 있다. 설치본 링크가 플러그인 캐시 밖이거나 VERSION 이 없으면 안내하지 않는다.
    static func check() -> AppUpdate? {
        guard let source = resolvedSource() else { return nil }
        let available = try? String(contentsOfFile: source + "/VERSION", encoding: .utf8)
        return AppUpdate.offer(installed: installedVersion, available: available)
    }

    /// 출처를 대조하고 맞으면 업데이트 작업을 깨운다. 결과는 메인 스레드로 돌려준다.
    static func verifyAndRequest(completion: @escaping (Outcome) -> Void) {
        let finish: (Outcome, ShellLog.Code) -> Void = { outcome, code in
            ShellLog.result("update", code: code)
            DispatchQueue.main.async { completion(outcome) }
        }
        guard let source = resolvedSource() else { return finish(.sourceDiffers, "outside-plugin-cache") }
        guard let version = ReleaseSource.pluginVersion(sourcePath: source),
              let url = ReleaseSource.treeURL(version: version) else {
            return finish(.releaseUnverified, "no-plugin-version")
        }
        fetchReleaseTree(url) { release in
            guard let release else { return finish(.releaseUnverified, "release-unverified") }
            guard let local = try? ReleaseSource.localBlobs(root: source) else {
                return finish(.sourceDiffers, "local-unreadable")
            }
            do {
                switch try UpdateTrigger().submit(comparison: ReleaseSource.compare(release: release, local: local),
                                                  source: source, version: version, now: Date()) {
                case .requested(let request): finish(.started(request), "requested")
                case .sourceDiffers: finish(.sourceDiffers, "source-differs")
                }
            } catch {
                finish(.requestFailed, ShellLog.Code(error: error))
            }
        }
    }

    /// 플러그인 설치본으로 설치한 맥이다. 업데이트는 플러그인이 먼저 새 버전이 되어야 한다.
    static var usesPlugin: Bool { resolvedSource() != nil }

    /// install.sh 가 적어 둔 레포 자리. 그 자리에 레포가 없으면 nil 이다.
    static var repository: String? {
        let recorded = try? String(contentsOf: NookPaths.support.appendingPathComponent(UpdateCommand.sourceFile), encoding: .utf8)
        guard let path = UpdateCommand.repository(recorded: recorded), FileManager.default.fileExists(atPath: path + "/.git") else { return nil }
        return path
    }

    /// 공개된 최신 버전을 받는다. 결과는 메인 스레드로 돌려준다.
    static func fetchLatest(completion: @escaping (AppVersion?) -> Void) {
        fetch(ReleaseCheck.url, accept: "text/plain") { data in
            let version = data.flatMap(ReleaseCheck.parse)
            ShellLog.result("update-check", code: version == nil ? "failed" : "ok")
            DispatchQueue.main.async { completion(version) }
        }
    }

    private static func fetchReleaseTree(_ url: URL, completion: @escaping ([String: String]?) -> Void) {
        fetch(url, accept: "application/vnd.github+json") { completion($0.flatMap(ReleaseSource.parseTree)) }
    }

    /// 인증 없이 받는다. 캐시 · 쿠키를 쓰지 않고 10초 안에 오지 않으면 실패다.
    private static func fetch(_ url: URL, accept: String, completion: @escaping (Data?) -> Void) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = releaseTimeout
        configuration.timeoutIntervalForResource = releaseTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: configuration)
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, _ in
            defer { session.finishTasksAndInvalidate() }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return completion(nil) }
            completion(data)
        }.resume()
    }

    /// 심볼릭 링크를 푼 앱 소스 경로. 플러그인 캐시 아래가 아니면 nil 이다.
    private static func resolvedSource() -> String? {
        guard let path = realPath(sourceLink), let cache = realPath(pluginCache),
              PluginSource.isInside(resolvedPath: path, cacheRoot: cache) else { return nil }
        return path
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
