import Foundation
import NookModules

/// 공개된 릴리즈로 앱을 업데이트한다 (#1525). 앱은 최신 릴리즈가 무엇인지만 확인하고 트리거 파일에 그 번호를 쓴다.
/// 받아서 빌드 · 설치하는 일은 launchd 가 띄우는 업데이트 작업(scripts/update.sh)이 한다. 이 앱의 자식이 아니라 이 앱의 권한을 물려받지 않는다 (ADR-0053).
/// 설치 방법(레포를 받음 · 플러그인)과 상관없이 같은 흐름이고, 같은 인증서로 다시 빌드해 권한이 유지된다.
enum AppUpdater {
    enum Outcome {
        case started(UpdateRequest)
        case upToDate
        case releaseUnknown
        case requestFailed
    }

    /// 설치된 앱의 버전. 빌드가 VERSION 을 번들 정보에 넣는다.
    static var installedVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private static let timeout: TimeInterval = 10

    /// 공개된 최신 릴리즈를 확인한다. 결과는 메인 스레드로 돌려준다.
    static func fetchLatest(completion: @escaping (PublishedRelease?) -> Void) {
        let finish: (PublishedRelease?) -> Void = { release in
            ShellLog.result("update-check", code: release == nil ? "failed" : "ok")
            DispatchQueue.main.async { completion(release) }
        }
        fetch(ReleaseCheck.latestURL, method: "HEAD") { landed, _ in
            guard let tag = ReleaseCheck.tag(redirectedTo: landed), let url = ReleaseCheck.versionURL(tag: tag) else { return finish(nil) }
            fetch(url, method: "GET") { _, data in
                finish(data.flatMap(ReleaseCheck.parse).flatMap { PublishedRelease(tag: tag, version: $0) })
            }
        }
    }

    /// 누른 순간의 최신 릴리즈를 다시 확인하고 업데이트 작업을 깨운다.
    static func request(completion: @escaping (Outcome) -> Void) {
        fetchLatest { release in
            guard let release else { return completion(.releaseUnknown) }
            guard AppUpdate.offer(installed: installedVersion, available: release.version.description) != nil else { return completion(.upToDate) }
            do {
                let request = try UpdateTrigger().submit(release, now: Date())
                ShellLog.result("update", code: "requested")
                completion(.started(request))
            } catch {
                ShellLog.result("update", code: ShellLog.Code(error: error))
                completion(.requestFailed)
            }
        }
    }

    /// 인증 없이 받는다. 캐시 · 쿠키를 쓰지 않고 10초 안에 오지 않으면 실패다. 끝에 도착한 주소와 내용을 돌려준다.
    private static func fetch(_ url: URL, method: String, completion: @escaping (URL?, Data?) -> Void) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: configuration)
        var request = URLRequest(url: url)
        request.httpMethod = method
        session.dataTask(with: request) { data, response, _ in
            defer { session.finishTasksAndInvalidate() }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return completion(nil, nil) }
            completion(response?.url, data)
        }.resume()
    }
}
