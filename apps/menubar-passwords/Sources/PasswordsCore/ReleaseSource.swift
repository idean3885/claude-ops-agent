import CryptoKit
import Foundation

/// 업데이트 버튼이 설치 명령을 실행하기 전에 플러그인 설치본의 앱 소스를 릴리스 태그의 트리와 대조한다 (#1389).
/// 설치본 경로의 플러그인 버전으로 태그 v<버전> 을 정하고, 그 태그의 앱 디렉토리 트리(blob 경로 · SHA)와
/// 로컬 파일의 git blob SHA-1 을 비교한다. 하나라도 다르거나 더 있거나 빠지면 실행하지 않는다.
public enum ReleaseSource {
    /// 레포 주소 상수는 여기 한 곳이다.
    public static let repository = "idean3885/claude-ops-agent"
    public static let appPath = "apps/menubar-passwords"

    /// 설치본 경로 <플러그인 캐시>/<마켓>/<플러그인>/<버전>/apps/menubar-passwords 에서 <버전> 을 읽는다.
    public static func pluginVersion(sourcePath: String) -> AppVersion? {
        var parts = sourcePath.split(separator: "/")
        let app = appPath.split(separator: "/")
        guard parts.count > app.count, Array(parts.suffix(app.count)) == app else { return nil }
        parts.removeLast(app.count)
        return parts.last.flatMap { AppVersion(String($0)) }
    }

    /// 태그의 앱 디렉토리 트리를 인증 없이 받는 주소.
    public static func treeURL(version: AppVersion) -> URL? {
        URL(string: "https://api.github.com/repos/\(repository)/git/trees/v\(version.description):\(appPath)?recursive=1")
    }

    /// 트리 응답에서 blob 경로 → SHA 를 읽는다. 대조할 수 없는 응답은 nil 이다:
    /// 모양이 다름 · 잘림(truncated) · blob 이 하나도 없음 · blob · tree 가 아닌 항목(서브모듈).
    public static func parseTree(_ data: Data) -> [String: String]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["truncated"] as? Bool == false,
              let entries = object["tree"] as? [[String: Any]] else { return nil }
        var blobs: [String: String] = [:]
        for entry in entries {
            switch entry["type"] as? String {
            case "tree":
                continue
            case "blob":
                guard let path = entry["path"] as? String, let sha = entry["sha"] as? String, isSHA1(sha) else { return nil }
                blobs[path] = sha
            default:
                return nil
            }
        }
        return blobs.isEmpty ? nil : blobs
    }

    /// git 이 blob 에 붙이는 SHA-1. 머리 "blob <크기>\0" 뒤에 내용을 붙여 해시한다.
    public static func blobSHA(_ content: Data) -> String {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(content.count)\0".utf8))
        hasher.update(data: content)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 앱 디렉토리 바로 아래 빌드 산출물 디렉토리(.build/ · dist/) 안의 파일은 대조하지 않는다. 이전 버전 빌드가 설치본 안에 남겼다.
    /// 같은 이름의 파일 · 링크 자체는 대조한다. 지금 빌드는 산출물을 설치본 밖에 둔다.
    public static func isBuildOutput(_ path: String) -> Bool {
        ["dist", ".build"].contains { path.hasPrefix($0 + "/") }
    }

    /// 릴리스 트리와 로컬 파일을 대조한다. 로컬의 빌드 산출물은 뺀다.
    public static func compare(release: [String: String], local: [String: String]) -> SourceComparison {
        let localSources = local.filter { !isBuildOutput($0.key) }
        for path in localSources.keys.sorted() {
            guard let releaseSHA = release[path] else { return .extraLocalFile(path) }
            if releaseSHA != localSources[path] { return .contentDiffers(path) }
        }
        if let missing = release.keys.sorted().first(where: { localSources[$0] == nil }) {
            return .missingLocalFile(missing)
        }
        return .matches
    }

    /// 로컬 앱 디렉토리의 파일 → blob SHA. 빌드 산출물 디렉토리는 내려가지 않는다.
    /// 심볼릭 링크는 git 처럼 대상 경로를 내용으로 본다. 일반 파일 · 디렉토리 · 링크 밖의 항목이 있으면 오류다.
    public static func localBlobs(root: String) throws -> [String: String] {
        let files = FileManager.default
        guard let walker = files.enumerator(atPath: root) else { throw LocalSourceError.unreadable }
        var blobs: [String: String] = [:]
        while let path = walker.nextObject() as? String {
            let full = root + "/" + path
            switch walker.fileAttributes?[.type] as? FileAttributeType {
            case .typeDirectory?:
                if isBuildOutput(path + "/") { walker.skipDescendants() }
            case .typeRegular?:
                guard let content = files.contents(atPath: full) else { throw LocalSourceError.unreadable }
                blobs[path] = blobSHA(content)
            case .typeSymbolicLink?:
                blobs[path] = blobSHA(Data(try files.destinationOfSymbolicLink(atPath: full).utf8))
            default:
                throw LocalSourceError.unsupportedItem
            }
        }
        return blobs
    }

    private static func isSHA1(_ text: String) -> Bool {
        text.count == 40 && text.allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

/// 대조 판정. matches 가 아니면 설치 명령을 실행하지 않는다.
public enum SourceComparison: Equatable {
    case matches
    case contentDiffers(String)
    case extraLocalFile(String)
    case missingLocalFile(String)
}

public enum LocalSourceError: Error {
    case unreadable
    case unsupportedItem
}
