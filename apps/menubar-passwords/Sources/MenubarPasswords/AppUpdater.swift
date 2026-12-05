import AppKit
import Darwin
import Foundation
import PasswordsCore

/// 플러그인 설치본으로 앱을 업데이트한다 (#1389, ADR-0051 「앱 버전은 VERSION 하나로, 롤포워드로 올린다」).
/// 업데이트는 설치 명령(install.sh)을 다시 실행하는 것이고, 같은 인증서로 다시 빌드해 권한이 유지된다.
/// 실행 전에 설치본 소스를 릴리스 태그의 트리와 대조하고, 터미널 창으로 띄운다.
/// 터미널은 launchd 가 띄우므로 이 앱의 자식이 아니고 앱의 손쉬운 사용 권한을 물려받지 않는다. 진행은 창에 보인다.
enum AppUpdater {
    enum Outcome {
        case started(Date)
        case sourceDiffers
        case releaseUnverified
        case terminalUnavailable
    }

    /// 설치된 앱의 버전. 빌드가 VERSION 을 번들 정보에 넣는다.
    static var installedVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private static var sourceLink: String { NSHomeDirectory() + "/.claude/ops-agent/current/" + ReleaseSource.appPath }
    private static var pluginCache: String { NSHomeDirectory() + "/.claude/plugins/cache" }
    private static let terminalBundleID = "com.apple.Terminal"
    private static let releaseTimeout: TimeInterval = 10

    /// 설치본이 더 높을 때만 값이 있다. 설치본 링크가 플러그인 캐시 밖이거나 VERSION 이 없으면 안내하지 않는다.
    static func check() -> AppUpdate? {
        guard let source = resolvedSource() else { return nil }
        let available = try? String(contentsOfFile: source + "/VERSION", encoding: .utf8)
        return AppUpdate.offer(installed: installedVersion, available: available)
    }

    /// 출처를 대조하고 맞으면 터미널 창으로 업데이트 명령을 연다. 결과는 메인 스레드로 돌려준다.
    static func verifyAndLaunch(completion: @escaping (Outcome, LogCode) -> Void) {
        let finish: (Outcome, LogCode) -> Void = { outcome, code in
            DispatchQueue.main.async { completion(outcome, code) }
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
            guard ReleaseSource.compare(release: release, local: local) == .matches else {
                return finish(.sourceDiffers, "source-differs")
            }
            DispatchQueue.main.async {
                openInTerminal(URL(fileURLWithPath: source + "/scripts/update.command")) { opened in
                    opened ? completion(.started(Date()), "launched") : completion(.terminalUnavailable, "terminal-open-failed")
                }
            }
        }
    }

    /// 릴리스 트리를 인증 없이 받는다. 캐시 · 쿠키를 쓰지 않고 10초 안에 오지 않으면 실패다.
    private static func fetchReleaseTree(_ url: URL, completion: @escaping ([String: String]?) -> Void) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = releaseTimeout
        configuration.timeoutIntervalForResource = releaseTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: configuration)
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, _ in
            defer { session.finishTasksAndInvalidate() }
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data else { return completion(nil) }
            completion(ReleaseSource.parseTree(data))
        }.resume()
    }

    private static func openInTerminal(_ script: URL, completion: @escaping (Bool) -> Void) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminalBundleID) else {
            return completion(false)
        }
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            DispatchQueue.main.async { completion(error == nil) }
        }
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
