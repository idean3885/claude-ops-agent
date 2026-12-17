import Darwin
import Foundation

/// 파일 키를 실행 동안만 꺼내 두는 자리 (docs/design/secrets.md 「흐름」 에이전트 실행, #1479).
///
/// 실행마다 앱 전용 디렉토리(0700) 아래에 실행 디렉토리(0700)를 새로 만들고 파일 키마다 0600 파일을 쓴다.
/// 명령이 끝나거나 실패 · 중단되면 실행 디렉토리를 통째로 지운다. 앱이 비정상 종료해 남은 것은 앱 시작 때 지운다.
/// `ssh -i` 처럼 경로를 받는 명령이 있어 파이프로는 넘길 수 없다.
public final class RunKeyFiles {
    public enum Failure: Error, Equatable {
        /// 디렉토리 · 파일을 만들거나 쓰지 못했다. errno 만 담는다.
        case writeFailed(Int32)
        /// 파일 키 내용을 읽지 못했다(base64 가 아니다).
        case unreadableFileKey(field: String)
    }

    public let root: URL

    /// root 는 이 앱만 쓰는 디렉토리다. 기본은 사용자 전용 임시 디렉토리 아래 `nook-run` 이다.
    public init(root: URL = RunKeyFiles.defaultRoot) {
        self.root = root
    }

    public static var defaultRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("nook-run", isDirectory: true)
    }

    /// 파일 키를 꺼낸다. 파일 키가 없으면 디렉토리를 만들지 않는다.
    /// 중간에 실패하면 이미 쓴 것을 지우고 던진다.
    public func stage(_ fields: [ResolvedField]) throws -> StagedKeyFiles {
        let files = fields.enumerated().filter { $0.element.isFile }
        guard !files.isEmpty else { return StagedKeyFiles(directory: nil, paths: [:]) }
        try Self.makePrivateDirectory(root)
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try Self.makePrivateDirectory(directory)
        let staged = StagedKeyFiles(directory: directory, paths: [:])
        do {
            var paths: [String: String] = [:]
            for (offset, field) in files {
                guard let contents = field.fileContents else { throw Failure.unreadableFileKey(field: field.name) }
                let file = directory.appendingPathComponent("\(offset)-\(Self.safeName(field.fileName))")
                try Self.writePrivateFile(contents, to: file)
                paths[field.name] = file.path
            }
            return StagedKeyFiles(directory: directory, paths: paths)
        } catch {
            staged.remove()
            throw error
        }
    }

    /// 앱 시작 때: 지난 실행이 남긴 실행 디렉토리를 모두 지운다. 실행 중인 명령이 없는 때만 부른다.
    public func removeLeftovers() {
        try? FileManager.default.removeItem(at: root)
    }

    /// 파일 이름은 표시용으로 저장된 원래 이름이다. 경로 조각 · 숨김 파일이 되지 않게 바꾼다.
    static func safeName(_ fileName: String?) -> String {
        let base = (fileName ?? "key").replacingOccurrences(of: "/", with: "_")
        let trimmed = base.hasPrefix(".") ? "_" + base.dropFirst() : base
        return trimmed.isEmpty ? "key" : trimmed
    }

    /// 0700 디렉토리. 이미 있으면 심볼릭 링크가 아닌 디렉토리인지 보고 권한을 0700 으로 맞춘다.
    private static func makePrivateDirectory(_ url: URL) throws {
        if mkdir(url.path, 0o700) == 0 { return }
        let code = errno
        guard code == EEXIST else { throw Failure.writeFailed(code) }
        var status = stat()
        guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR, status.st_uid == getuid() else {
            throw Failure.writeFailed(EEXIST)
        }
        guard chmod(url.path, 0o700) == 0 else { throw Failure.writeFailed(errno) }
    }

    /// 처음부터 0600 으로 만든다. 만든 뒤 권한을 바꾸면 그 사이 다른 사용자가 열 틈이 생긴다.
    /// 있는 파일 · 심볼릭 링크는 따라가지 않고 실패한다.
    private static func writePrivateFile(_ contents: Data, to url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.writeFailed(errno) }
        defer { close(descriptor) }
        guard fchmod(descriptor, 0o600) == 0 else { throw Failure.writeFailed(errno) }
        try contents.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                guard written > 0 else { throw Failure.writeFailed(errno) }
                offset += written
            }
        }
    }
}

/// 한 번의 실행에 꺼낸 파일 키. 칸 이름 → 임시 파일 경로. remove() 로 디렉토리째 지운다.
public final class StagedKeyFiles {
    public let directory: URL?
    public let paths: [String: String]
    private let lock = NSLock()
    private var removed = false

    init(directory: URL?, paths: [String: String]) {
        self.directory = directory
        self.paths = paths
    }

    /// 여러 번 불러도 한 번만 지운다. 명령 종료 · 실행 실패 · 거부 어느 길에서 불러도 된다.
    public func remove() {
        lock.lock()
        defer { lock.unlock() }
        guard !removed, let directory else { return }
        removed = true
        try? FileManager.default.removeItem(at: directory)
    }
}

/// 명령 인자의 자리 표시 `{{환경변수이름}}` 를 파일 키의 임시 파일 경로로 바꾼다 (#1479).
/// 파일 키만 바꾼다. 텍스트 칸 값은 인자에 넣지 않는다(프로세스 목록에 보인다). 모르는 이름은 그대로 둔다.
/// 허용 목록은 바꾸기 전 인자로 대조한다. 바꾼 뒤 대조하면 경로가 실행마다 달라 목록에 적을 수 없다.
public enum RunArguments {
    public static func substitute(_ arguments: [String], paths: [String: String]) -> [String] {
        guard !paths.isEmpty else { return arguments }
        return arguments.map { argument in
            paths.reduce(argument) { text, entry in
                text.replacingOccurrences(of: "{{\(entry.key)}}", with: entry.value)
            }
        }
    }
}
