import Foundation

/// 앱에서 자식 프로세스를 띄우는 유일한 자리 (ADR-0053 「컨테이너 다이어그램」 허용된 명령, #1468).
/// 셀프테스트가 이 파일 밖의 프로세스 생성을 막는다.
///
/// 표준 입력은 실행 내용이 준 바이트를 파이프로 넘기고 닫는다. 없으면 비운다(/dev/null). 어댑터가 값을 넘기는 유일한 통로다(#1485). 표준 출력 · 표준 에러는 각각 OutputMasker 로 칸 값을 가려 넘긴다.
/// 가리지 않은 출력은 이 파일 밖으로 나가지 않는다. 종료 코드는 명령의 것이고, 시그널로 끝나면 128 + 시그널 번호다.
public final class ChildProcessRunner: CommandRunning {
    private let terminationGrace: TimeInterval

    /// terminationGrace: 끝내라고(SIGTERM) 보낸 뒤 그래도 살아 있으면 SIGKILL 을 보내기까지 기다리는 시간.
    public init(terminationGrace: TimeInterval = 3) {
        self.terminationGrace = terminationGrace
    }

    public func start(_ launch: CommandLaunch, output: @escaping (AgentOutputStream, Data) -> Void,
                      completion: @escaping (Int32) -> Void) throws -> CommandHandle {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch.executable)
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.currentDirectoryURL = URL(fileURLWithPath: launch.workingDirectory, isDirectory: true)
        let standardInput = launch.standardInput.map { _ in Pipe() }
        process.standardInput = standardInput ?? FileHandle.nullDevice
        let standardOutput = Pipe()
        let standardError = Pipe()
        process.standardOutput = standardOutput
        process.standardError = standardError

        let finished = DispatchGroup()
        finished.enter()
        process.terminationHandler = { _ in finished.leave() }
        try process.run()
        // 부모 쪽 쓰기 끝을 닫아야 자식이 끝날 때 읽기가 끝(EOF)을 본다.
        try? standardOutput.fileHandleForWriting.close()
        try? standardError.fileHandleForWriting.close()
        if let standardInput, let data = launch.standardInput {
            // 자식이 읽는 속도를 기다리며 쓰므로 따로 쓴다. 다 쓰면 닫아 자식이 끝(EOF)을 본다. 자식이 먼저 끝나 쓰기가 실패해도 그대로 닫는다.
            try? standardInput.fileHandleForReading.close()
            // 자식이 다 읽기 전에 끝나면 쓰기가 SIGPIPE 로 앱을 끝낸다. 이 파이프만 시그널 대신 오류로 받는다.
            _ = fcntl(standardInput.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .userInitiated).async {
                try? standardInput.fileHandleForWriting.write(contentsOf: data)
                try? standardInput.fileHandleForWriting.close()
            }
        }

        for (pipe, stream) in [(standardOutput, AgentOutputStream.standardOutput), (standardError, .standardError)] {
            finished.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                Self.relay(pipe.fileHandleForReading, stream: stream, secrets: launch.secrets, output: output)
                finished.leave()
            }
        }
        finished.notify(queue: .global(qos: .userInitiated)) {
            completion(Self.exitCode(process))
        }
        return Handle(process: process, grace: terminationGrace)
    }

    private static func relay(_ handle: FileHandle, stream: AgentOutputStream, secrets: [Data],
                              output: (AgentOutputStream, Data) -> Void) {
        var masker = OutputMasker(secretBytes: secrets)
        while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            let masked = masker.feed(chunk)
            if !masked.isEmpty { output(stream, masked) }
        }
        let rest = masker.finish()
        if !rest.isEmpty { output(stream, rest) }
        try? handle.close()
    }

    private static func exitCode(_ process: Process) -> Int32 {
        process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
    }

    private final class Handle: CommandHandle {
        private let process: Process
        private let grace: TimeInterval

        init(process: Process, grace: TimeInterval) {
            self.process = process
            self.grace = grace
        }

        func terminate() {
            guard process.isRunning else { return }
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [process] in
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }
}
