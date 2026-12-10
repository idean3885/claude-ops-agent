import Foundation

/// 앱 버전 (ADR-0051 「앱 버전은 VERSION 하나로, 롤포워드로 올린다」). X.Y.Z 이고 자리마다 숫자로 비교한다.
/// 앞뒤 공백 · 줄바꿈은 VERSION 파일의 끝 줄바꿈이라 떼고 읽는다. 그 밖의 모양은 비교할 수 없는 값이다.
public struct AppVersion: Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap(Self.number)
        guard numbers.count == 3 else { return nil }
        major = numbers[0]
        minor = numbers[1]
        patch = numbers[2]
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// SemVer 2.0.0 의 숫자 자리: 숫자만, 0 이 아니면 0 으로 시작하지 않는다.
    private static func number(_ part: Substring) -> Int? {
        guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        guard part == "0" || part.first != "0" else { return nil }
        return Int(part)
    }
}

/// 팝오버 버전 줄이 업데이트 버튼이 되는 조건. 플러그인 설치본의 버전이 설치된 앱보다 높을 때만 있다.
public struct AppUpdate: Equatable {
    public let installed: AppVersion
    public let available: AppVersion

    public static func offer(installed: String?, available: String?) -> AppUpdate? {
        guard let installed = installed.flatMap(AppVersion.init),
              let available = available.flatMap(AppVersion.init),
              installed < available else { return nil }
        return AppUpdate(installed: installed, available: available)
    }
}

/// 업데이트 명령을 실행해도 되는 앱 소스 자리. 심볼릭 링크를 푼 경로가 플러그인 캐시 아래여야 한다.
public enum PluginSource {
    public static func isInside(resolvedPath: String, cacheRoot: String) -> Bool {
        let path = components(resolvedPath)
        let root = components(cacheRoot)
        guard resolvedPath.hasPrefix("/"), cacheRoot.hasPrefix("/"), !root.isEmpty,
              !path.contains(".."), !path.contains(".") else { return false }
        return path.count > root.count && Array(path.prefix(root.count)) == root
    }

    private static func components(_ path: String) -> [Substring] {
        path.split(separator: "/")
    }
}
