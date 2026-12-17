import CryptoKit
import Foundation
import NookCore
import Security

/// 에이전트 요청을 받는 XPC 리스너 (ADR-0053 「컨테이너 다이어그램」, 실측 3, #1468).
///
/// launchd 가 이 앱을 띄웠을 때만 Mach 서비스가 등록된다(install.sh 의 LaunchAgent). 연결 서명 요건은
/// 앱 자신을 서명한 잎 인증서의 SHA-1 로 만든다. 같은 인증서로 서명한 nook 만 붙고, 다른 프로그램은 연결부터 거부된다.
/// 애드혹 서명이면 인증서가 없어 요건을 만들 수 없으므로 리스너를 열지 않는다(모든 연결 거부).
final class AgentListener: NSObject, NSXPCListenerDelegate {
    enum StartResult {
        case listening
        /// 서명 인증서가 없다(애드혹 · 서명 없음).
        case unsigned
    }

    private let service: AgentService
    private var listener: NSXPCListener?

    init(service: AgentService) {
        self.service = service
    }

    func start() -> StartResult {
        guard let requirement = AgentWire.signingRequirement(leafCertificate: Self.ownLeafCertificate()) else {
            return .unsigned
        }
        let listener = NSXPCListener(machServiceName: AgentWire.machServiceName)
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = self
        listener.resume()
        self.listener = listener
        return .listening
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = AgentSession(service: service, connection: connection)
        connection.exportedInterface = AgentWire.serviceInterface()
        connection.exportedObject = session
        connection.remoteObjectInterface = AgentWire.outputInterface()
        // 명령줄 도구가 끝나거나(Ctrl-C 포함) 연결이 끊기면 실행 중인 명령을 끝낸다.
        connection.invalidationHandler = { [weak session] in session?.cancel() }
        connection.interruptionHandler = { [weak session] in session?.cancel() }
        connection.resume()
        return true
    }

    /// 실행 중인 이 앱의 서명에서 잎 인증서(DER)를 읽는다. 애드혹이면 인증서가 없어 nil 이다.
    private static func ownLeafCertificate() -> Data? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let details = information as? [String: Any],
              let certificates = details[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        return SecCertificateCopyData(leaf) as Data
    }
}

/// 연결 하나의 요청 처리. 금고 · 지문 · 승인은 메인 큐에서 다룬다(팝오버 · 단축키와 같은 자리).
/// 지문 확인 대화상자를 기다리는 동안 메인 큐가 멈추는 것은 팝오버의 「지문으로 열기」와 같다.
final class AgentSession: NSObject, NookAgentService {
    private let service: AgentService
    private weak var connection: NSXPCConnection?
    private var running: CommandHandle?
    private var cancelled = false

    init(service: AgentService, connection: NSXPCConnection) {
        self.service = service
        self.connection = connection
    }

    func run(_ request: Data, reply: @escaping (Int32, String?) -> Void) {
        guard let decoded = try? JSONDecoder().decode(AgentRunRequest.self, from: request) else {
            reply(AgentExitCode.usage, "요청을 읽지 못했다")
            return
        }
        let callerPID = connection?.processIdentifier ?? 0
        let output = connection?.remoteObjectProxy as? NookAgentOutput
        DispatchQueue.main.async { [self] in
            guard !cancelled else { return }
            running = service.run(decoded, callerPID: callerPID, output: { stream, data in
                output?.write(data, stream: stream.rawValue)
            }, completion: { result in
                switch result {
                case .success(let exitCode): reply(exitCode, nil)
                case .failure(let denial): reply(AgentExitCode.denied, denial.message)
                }
            })
        }
    }

    /// 항목 보기 (#1485). 값 없는 AgentShownItem 만 답한다.
    func show(_ item: String, reply: @escaping (Data?, String?) -> Void) {
        DispatchQueue.main.async { [self] in
            do {
                reply(try JSONEncoder().encode(try service.show(item)), nil)
            } catch let denial as AgentService.Denial {
                reply(nil, denial.message)
            } catch {
                reply(nil, "항목을 읽지 못했다")
            }
        }
    }

    /// 항목으로 동작 요청 (#1485). 앱이 어댑터로 대상에 건네고 가린 출력만 흘려보낸다.
    func connect(_ request: Data, reply: @escaping (Int32, String?) -> Void) {
        guard let decoded = try? JSONDecoder().decode(AgentConnectRequest.self, from: request),
              (decoded.body?.count ?? 0) <= AgentConnectRequest.bodyLimit else {
            reply(AgentExitCode.usage, "요청을 읽지 못했다")
            return
        }
        let callerPID = connection?.processIdentifier ?? 0
        let output = connection?.remoteObjectProxy as? NookAgentOutput
        DispatchQueue.main.async { [self] in
            guard !cancelled else { return }
            running = service.connect(decoded, callerPID: callerPID, output: { stream, data in
                output?.write(data, stream: stream.rawValue)
            }, completion: { result in
                switch result {
                case .success(let exitCode): reply(exitCode, nil)
                case .failure(let denial): reply(AgentExitCode.denied, denial.message)
                }
            })
        }
    }

    /// 항목 목록 (#1483). 값 없는 AgentListedItem 만 답한다.
    func list(reply: @escaping (Data?, String?) -> Void) {
        let callerPID = connection?.processIdentifier ?? 0
        DispatchQueue.main.async { [self] in
            do {
                reply(try JSONEncoder().encode(try service.list(callerPID: callerPID)), nil)
            } catch let denial as AgentService.Denial {
                reply(nil, denial.message)
            } catch {
                reply(nil, "항목 목록을 읽지 못했다")
            }
        }
    }

    /// 연결이 끊겼다. 실행 중인 명령을 끝내고, 아직 시작 전이면 시작하지 않는다.
    func cancel() {
        DispatchQueue.main.async { [self] in
            cancelled = true
            running?.terminate()
            running = nil
        }
    }
}
