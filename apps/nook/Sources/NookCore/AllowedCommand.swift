import Foundation

/// 허용 목록의 명령 하나 (ADR-0053 「도메인」 허용 목록, #1468). 사람이 등록 화면에서 항목마다 정한다.
/// 실행 파일은 절대 경로이고, 인자 앞부분을 정하면 요청한 인자가 그것으로 시작할 때만 허용한다.
public struct AllowedCommand: Equatable, Hashable, Codable {
    public var executable: String
    public var argumentPrefix: [String]

    public init(executable: String, argumentPrefix: [String] = []) {
        self.executable = executable
        self.argumentPrefix = argumentPrefix
    }

    /// 요청한 명령(경로를 풀고 심볼릭 링크를 해석한 실행 파일)과 인자가 이 줄에 맞는가.
    /// 등록한 경로도 심볼릭 링크를 해석해 비교한다. 등록할 때는 링크로 적고 실행은 실제 파일로 와도 같은 명령이다.
    public func permits(resolvedExecutable: String, arguments: [String]) -> Bool {
        let allowed = CommandResolver.realPath(executable) ?? executable
        return allowed == resolvedExecutable && arguments.starts(with: argumentPrefix)
    }

    /// 셸과 env 는 인자로 받은 아무 명령이나 실행한다. 허용 목록에 넣으면 목록이 사실상 전부 허용이 된다.
    public var runsArbitraryCommands: Bool {
        let names = [executable, CommandResolver.realPath(executable) ?? executable].map { ($0 as NSString).lastPathComponent }
        return names.contains { Self.arbitraryCommandRunners.contains($0) }
    }

    public static let arbitraryCommandRunners: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "tcsh", "csh", "fish", "env", "osascript", "python", "python3", "node", "ruby", "perl", "swift", "xargs"]
}

extension VaultItem {
    /// 파일 키(PEM) 항목의 기본 허용 명령. 파일 키는 SSH 접속용이라 목록을 비워 두면 ssh 를 허용한다.
    /// 사람이 목록을 하나라도 적으면 그 목록이 기본을 대신한다(오버라이드) (#1479).
    public static let fileKeyDefaultCommands = [AllowedCommand(executable: "/usr/bin/ssh")]

    /// 실제로 대조하는 허용 목록. 적어 둔 목록이 있으면 그것, 없으면 파일 키 항목만 기본 목록, 그 밖은 빈 목록(거부).
    public var effectiveAllowedCommands: [AllowedCommand] {
        if !allowedCommands.isEmpty { return allowedCommands }
        return fields.contains(where: \.isFile) ? Self.fileKeyDefaultCommands : []
    }

    /// 허용 목록 대조. 대조할 목록이 비어 있으면 거부한다(디폴트 디나이).
    public func permits(resolvedExecutable: String, arguments: [String]) -> Bool {
        effectiveAllowedCommands.contains { $0.permits(resolvedExecutable: resolvedExecutable, arguments: arguments) }
    }
}

/// 에이전트가 보낸 명령 이름을 실행 파일의 실제 경로로 푼다 (#1468).
/// 「/」가 들어 있으면 작업 디렉토리 기준 경로, 아니면 호출자가 보낸 PATH 의 절대 경로 디렉토리에서 찾는다.
/// 찾은 경로는 심볼릭 링크를 해석한 실제 파일이다. 허용 목록은 이 경로와 비교한다.
public enum CommandResolver {
    public enum Failure: Error, Equatable {
        case notFound
    }

    public static func resolve(_ command: String, path: String?, workingDirectory: String) throws -> String {
        guard !command.isEmpty else { throw Failure.notFound }
        if command.contains("/") {
            let candidate = command.hasPrefix("/") ? command : (workingDirectory as NSString).appendingPathComponent(command)
            guard let resolved = executableRealPath(candidate) else { throw Failure.notFound }
            return resolved
        }
        // 빈 칸 · 상대 경로 디렉토리는 작업 디렉토리를 뜻한다. 작업 디렉토리에 둔 같은 이름 파일로 바꿔치지 못하게 건너뛴다.
        for directory in (path ?? "").split(separator: ":").map(String.init) where directory.hasPrefix("/") {
            if let resolved = executableRealPath((directory as NSString).appendingPathComponent(command)) {
                return resolved
            }
        }
        throw Failure.notFound
    }

    /// 심볼릭 링크를 모두 해석한 실제 경로. 파일이 없으면 nil.
    public static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func executableRealPath(_ path: String) -> String? {
        guard let resolved = realPath(path) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory), !isDirectory.boolValue,
              access(resolved, X_OK) == 0 else { return nil }
        return resolved
    }
}

/// 칸 값을 넣을 환경 변수 이름 (#1468).
public enum EnvironmentName {
    /// [A-Z_][A-Z0-9_]* (ASCII).
    public static func isValid(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first else { return false }
        func isUpper(_ scalar: Unicode.Scalar) -> Bool { ("A"..."Z").contains(scalar) }
        func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }
        guard isUpper(first) || first == "_" else { return false }
        return name.unicodeScalars.allSatisfy { isUpper($0) || isDigit($0) || $0 == "_" }
    }

    /// 흔한 한글 키 이름(아이디 · 암호 · 비밀번호)의 기본 이름. 등록 화면에 환경 변수 편집칸이 없어
    /// 이 이름들이 없으면 웹 로그인 항목에 AI 허용 명령을 넣을 수 없다 (#1472).
    static let knownNames = ["아이디": "USERNAME", "암호": "PASSWORD", "비밀번호": "PASSWORD"]

    /// 칸 이름을 대문자 · 밑줄로 바꾼 기본 이름. 영문은 대문자로, 숫자는 그대로, 공백 · 기호는 밑줄로 바꾼다.
    /// ASCII 가 아닌 글자(한글 칸 이름 등)가 있으면 바꿀 규칙이 없어 nil 이고, 사람이 이름을 정한다.
    public static func defaultName(for fieldName: String) -> String? {
        let trimmed = fieldName.trimmingCharacters(in: .whitespaces)
        if let known = knownNames[trimmed] { return known }
        guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        var mapped = ""
        for scalar in trimmed.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar) {
                mapped.append(Character(scalar).uppercased())
            } else {
                mapped.append("_")
            }
        }
        if let first = mapped.unicodeScalars.first, ("0"..."9").contains(first) { mapped = "_" + mapped }
        return isValid(mapped) ? mapped : nil
    }
}

/// 허용된 명령의 실행 환경 (#1468): 호출자가 보낸 환경에 칸 값을 더한다. 칸과 같은 이름의 변수는 칸 값이 덮는다.
/// 파일 키는 값 대신 실행 동안 꺼낸 임시 파일의 경로를 넣는다 (#1479). filePaths 는 칸 이름 → 경로다.
public enum RunEnvironment {
    public enum Failure: Error, Equatable {
        /// 환경 변수 이름이 없는 칸이 있다. 이름을 정하기 전에는 실행하지 않는다.
        case missingEnvironmentName(field: String)
        /// 파일 키의 임시 파일이 없다.
        case missingFilePath(field: String)
    }

    public static func build(callerEnvironment: [String: String], fields: [VaultItem.Field],
                             filePaths: [String: String] = [:]) throws -> [String: String] {
        var environment = callerEnvironment
        for field in fields {
            guard let name = field.effectiveEnvironmentName else { throw Failure.missingEnvironmentName(field: field.name) }
            if field.isFile {
                guard let path = filePaths[field.name] else { throw Failure.missingFilePath(field: field.name) }
                environment[name] = path
            } else {
                environment[name] = field.value
            }
        }
        return environment
    }

    /// 자리 표시에 쓰는 환경 변수 이름 → 파일 키 임시 파일 경로.
    public static func placeholderPaths(fields: [VaultItem.Field], filePaths: [String: String]) -> [String: String] {
        var paths: [String: String] = [:]
        for field in fields where field.isFile {
            if let name = field.effectiveEnvironmentName, let path = filePaths[field.name] { paths[name] = path }
        }
        return paths
    }
}
