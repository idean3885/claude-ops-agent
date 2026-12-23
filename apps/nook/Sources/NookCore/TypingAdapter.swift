import Foundation

/// 키 입력을 보내는 자리. 앱이 AppKit 키 입력기로 구현하고, 테스트는 가짜를 쓴다. 종료 코드 0 이 입력함이다.
public protocol KeyTyping: AnyObject {
    func type(_ steps: [TypingStep]) -> Int32
    /// 웹 로그인 화면의 입력란을 찾아 아이디와 암호를 한 번에 넣는다 (#1575). 넣을 자리를 정하지 못하면 nil 이고, 그때는 타이핑한다.
    func fill(_ login: LoginCredentials) -> Int32?
}

/// 타이핑 어댑터 (ADR-0053 「도메인」 어댑터, docs/design/secrets.md 「흐름」 단축키 입력, #1485). NookCore 에는 입력 순서 → 타이핑 단계의 모양만 두고,
/// 실제 키 입력은 앱이 주입한다. 앞 앱 대조는 단축키 입력(앱)이 이 어댑터를 부르기 전에 한다.
///   type               웹 로그인 화면이면 아이디 · 암호를 한 번에 넣고(#1575), 아니면 입력 순서대로 필드 · Tab · Enter
///   type-field <이름>  필드 하나
/// 앞 앱의 입력란을 바꾸므로 쓰기로 판정한다. 에이전트 요청은 항목 종류로 이 어댑터를 고르지 않는다(VaultItem.deliveryAdapter).
public final class TypingAdapter: CredentialAdapter {
    public let kind = AdapterKind.typing
    private let typer: KeyTyping

    public init(typer: KeyTyping) {
        self.typer = typer
    }

    public func access(of request: DeliveryRequest) throws -> Access {
        switch (request.action, request.arguments.count) {
        case ("type", 0), ("type-field", 1): return .write
        default: throw AdapterRejection.unsupportedAction(request.action)
        }
    }

    public func deliver(_ request: DeliveryRequest, context: DeliveryContext, output: @escaping (AgentOutputStream, Data) -> Void,
                        completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) throws -> CommandHandle {
        let steps = try Self.steps(request, fields: context.fields)
        guard !steps.isEmpty else { throw AdapterRejection.badArguments("입력 순서가 비어 있다") }
        let login = request.action == "type" ? LoginFill.credentials(of: request.item, fields: context.fields) : nil
        let code = login.flatMap(typer.fill) ?? typer.type(steps)
        completion(.success(DeliveryOutcome(exitCode: code, accepted: code == 0)))
        return Typed()
    }

    /// 입력 순서 · 필드 하나를 타이핑 단계로. 파일 키는 붙여 넣는다(#1544). 가리키는 필드가 없으면 아무것도 치지 않는다.
    public static func steps(_ request: DeliveryRequest, fields: [ResolvedField]) throws -> [TypingStep] {
        func text(_ name: String) throws -> TypingStep {
            guard let field = fields.first(where: { $0.name == name }) else { throw AdapterRejection.badArguments("필드가 없다") }
            guard field.field.isFile == field.isFile else { throw AdapterRejection.unsafeValue(.fileKey) }
            guard field.isFile else { return .text(field.value) }
            guard let text = FileKeyPaste.pasteText(base64: field.value) else { throw AdapterRejection.unsafeValue(.fileKey) }
            return .paste(text)
        }
        switch request.action {
        case "type":
            return try request.item.deliveryOrder.map { step in
                switch step {
                case .field(let name): return try text(name)
                case .tab: return .tab
                case .enter: return .enter
                }
            }
        case "type-field":
            guard request.arguments.count == 1 else { throw AdapterRejection.badArguments("type-field <필드 이름> 형식이다") }
            return [try text(request.arguments[0])]
        default:
            throw AdapterRejection.unsupportedAction(request.action)
        }
    }
}

/// 타이핑은 부르는 동안 끝난다. 끝낼 것이 없다.
private final class Typed: CommandHandle {
    func terminate() {}
}
