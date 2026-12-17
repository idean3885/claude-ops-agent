import Foundation

/// 키체인에서 값을 읽는 자리 (docs/design/secrets.md 「흐름」 이관, #1469). 앱이 직접 읽고 에이전트를 거치지 않는다.
/// 키 이름(계정 속성) 목록은 값을 복호화하지 않아 대화상자가 뜨지 않는다. 값은 사람이 「옮기기」를 누른 뒤에만 읽는다.
public protocol KeychainItemSource {
    /// 서비스의 키 이름 목록. 값은 읽지 않는다.
    func accountNames(service: String) throws -> [String]
    /// 키 하나의 값. 다른 프로그램이 만든 항목이면 macOS 키체인 확인 대화상자가 뜰 수 있다.
    func secretData(service: String, account: String) throws -> Data
}

/// 키체인 읽기 실패. 상태 번호만 담는다.
public struct KeychainReadFailure: Error, Equatable {
    public let status: Int32

    public init(status: Int32) { self.status = status }
}

/// 이관의 원천. 사람이 적은 키체인 서비스(원천 1)와 이전 암호 앱 항목(원천 2)이다.
public enum ImportOrigin: Equatable {
    /// 일반 암호 항목의 계정 속성이 키 이름이다. 마지막 `/` 앞이 항목, 뒤가 칸이다.
    case service(String)
    /// ADR-0051 앱 항목. 계정 속성이 호스트, 값이 아이디 · 암호 JSON 이다.
    case previousApp

    public var service: String {
        switch self {
        case .service(let name): return name
        case .previousApp: return KeychainImport.previousAppService
        }
    }
}

/// 옮길 항목 하나의 계획. 이름 · 칸 이름 · 키 이름만 담고 값은 담지 않는다.
public struct PlannedItem: Equatable, Identifiable {
    public var id: String { path }
    /// 원래 키의 항목 경로(마지막 `/` 앞 전체, 원천 2 는 호스트). 묶음과 화면에서 고친 환경을 이어받는 키다.
    public let path: String
    /// 금고에 들어가는 이름. 원천 1 은 항목 경로에 `/` 가 있으면 첫 조각을 뗀 나머지, 없으면 경로 그대로다.
    public let name: String
    /// 화면에서 고친다. 원천 1 은 항목 경로에 `/` 가 있을 때 첫 조각, 없거나 원천 2 면 빈 값이 기본이다.
    /// 환경을 고쳐도 이름은 그대로다.
    public var environment: String
    public let destination: VaultItem.Destination
    public let keys: [PlannedKey]

    public var fieldNames: [String] { keys.flatMap(\.fieldNames) }

    /// 금고에서 이 항목을 가리킬 「환경/이름」.
    public var reference: String {
        let trimmed = environment.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? name : "\(trimmed)/\(name)"
    }
}

/// 키체인 키 하나와 그 키가 채우는 칸 이름. 원천 1 은 칸 하나, 원천 2 는 아이디 · 암호 둘이다.
public struct PlannedKey: Equatable {
    public let account: String
    public let fieldNames: [String]
}

/// 옮기지 못하는 키와 사유. 키 이름만 담는다.
public struct KeyFailure: Equatable {
    public enum Reason: Equatable {
        /// 키 이름의 조각이 비어 항목 · 칸으로 나눌 수 없다(빈 이름 · 앞뒤 슬래시 · 겹친 슬래시).
        case unsplittableName
        /// 이전 암호 앱 항목의 키 이름이 호스트 규칙을 지키지 않는다.
        case invalidHost
        /// 키체인 확인 대화상자에서 거부했다.
        case denied
        /// 미리보기 뒤 키가 없어졌다.
        case missing
        /// 그 밖의 키체인 읽기 실패. 상태 번호다.
        case readFailed(Int32)
        /// 원천 1 의 값이 UTF-8 글자가 아니다.
        case notText
        /// 원천 2 의 값이 아이디 · 암호 형식이 아니다.
        case notCredential
        /// 원래 키 없이 접근 목록 되돌리기 흔적(`<호스트>.repair`)만 남았다. 값이 그 흔적에만 있을 수 있다.
        case orphanRepair
        /// 같은 항목의 다른 키가 실패해 항목째 옮기지 않았다.
        case otherKeyFailed
        /// 항목 검사를 통과하지 못했다(환경 변수 이름이 겹치는 칸 등).
        case rejected(VaultItem.Rejection)
    }

    public let account: String
    public let reason: Reason
}

/// 옮기기 전 화면의 모델. 항목 · 칸 이름 · 개수만 있고 값은 없다.
public struct ImportPlan: Equatable {
    public let origin: ImportOrigin
    public var items: [PlannedItem]
    /// 항목으로 나눌 수 없는 키. 원래 키 수에 들고 결과에서 실패로 센다.
    public let unusableKeys: [KeyFailure]
    /// 원천 2 의 회전 보류가 있는 호스트. 옮기지 않고 안내만 한다.
    public let pendingAccounts: [String]
    /// 원천 2 의 중단된 접근 목록 되돌리기 흔적(`<호스트>.repair`). 옮기지 않고 안내만 하고, 원래 키 수에 들고 건너뜀으로 센다.
    public var repairAccounts: [String] = []

    public var keyCount: Int { items.reduce(0) { $0 + $1.keys.count } + unusableKeys.count + repairAccounts.count }
}

/// 이관 결과. 키 이름 · 항목 이름 · 개수만 담는다.
public struct ImportResult: Equatable {
    public let service: String
    public var originalKeys = 0
    public var movedKeys = 0
    public var movedFields = 0
    public var skippedKeys = 0
    public var movedItems: [String] = []
    /// 같은 이름의 항목이 금고에 있어 건너뛴 항목.
    public var skippedItems: [String] = []
    public var failures: [KeyFailure] = []
    public var pendingAccounts: [String] = []
    /// 중단된 접근 목록 되돌리기 흔적. 건너뛴 키 수에 든다.
    public var repairAccounts: [String] = []

    public init(service: String) { self.service = service }

    /// 원래 키를 모두 옮겼거나 이미 있어 건너뛰었고 실패가 없을 때만, 원래 키체인 항목을 지워도 된다고 안내한다.
    /// 앱은 지우지 않는다.
    public var allowsDeletingSource: Bool {
        failures.isEmpty && originalKeys == movedKeys + skippedKeys
    }
}

/// 이관 (docs/design/secrets.md 「흐름」 이관, #1469). 계획은 키 이름만으로 세우고, 실행은 값을 읽어 금고에 한 번 저장한다.
public enum KeychainImport {
    /// ADR-0051 앱이 항목을 둔 서비스. 회전 보류는 뒤에 `.pending` 을 붙인 서비스다.
    public static let previousAppService = "ops-agent.menubar-passwords"
    public static var previousAppPendingService: String { previousAppService + ".pending" }
    /// 슬래시가 없는 키의 칸 이름.
    public static let singleFieldName = "값"

    public enum Rejection: Error, Equatable {
        case emptyService
        /// 이전 암호 앱 서비스는 값 형식이 달라 원천 2 로 옮긴다.
        case previousAppService
    }

    /// 키 이름을 항목 이름과 칸 이름으로 나눈다. 마지막 `/` 앞이 항목, 뒤가 칸이다.
    /// 슬래시가 없으면 항목 이름이 키 이름이고 칸 이름은 「값」이다. 조각 하나라도 비면(공백만 포함) 나누지 않는다.
    public static func split(_ account: String) -> (item: String, field: String)? {
        let pieces = account.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard pieces.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        guard pieces.count > 1 else { return (account, singleFieldName) }
        return (pieces.dropLast().joined(separator: "/"), pieces[pieces.count - 1])
    }

    /// 항목 경로를 환경 기본값과 이름으로 나눈다. 경로에 `/` 가 있으면 첫 조각이 환경, 나머지가 이름이다.
    /// 없으면 경로가 곧 이름이고 환경은 빈 값이다(조각 둘인 키 `team/api-key` 의 `team`).
    public static func environmentAndName(forItemPath path: String) -> (environment: String, name: String) {
        guard let slash = path.firstIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }

    /// 이전 암호 앱의 접근 목록 되돌리기가 중간에 멈추면 남는 임시 계정의 끝.
    public static let repairSuffix = ".repair"

    /// 원천 1 계획: 키 이름만으로 항목을 묶는다. 항목 · 칸은 키 이름 순서다.
    public static func plan(service: String, accounts: [String]) -> ImportPlan {
        var grouped: [String: [PlannedKey]] = [:]
        var unusable: [KeyFailure] = []
        for account in Set(accounts).sorted() {
            guard let (item, field) = split(account) else {
                unusable.append(KeyFailure(account: account, reason: .unsplittableName))
                continue
            }
            grouped[item, default: []].append(PlannedKey(account: account, fieldNames: [field]))
        }
        let items = grouped.keys.sorted().map { path -> PlannedItem in
            let (environment, name) = environmentAndName(forItemPath: path)
            return PlannedItem(path: path, name: name, environment: environment, destination: .none, keys: grouped[path]!)
        }
        return ImportPlan(origin: .service(service), items: items, unusableKeys: unusable, pendingAccounts: [])
    }

    /// 원천 2 계획: 호스트마다 웹 목적지 항목 하나, 칸 「아이디」 · 「암호」다. 회전 보류는 옮기지 않는다.
    public static func planPreviousApp(accounts: [String], pendingAccounts: [String]) -> ImportPlan {
        var items: [PlannedItem] = []
        var unusable: [KeyFailure] = []
        var repairs: [String] = []
        let all = Set(accounts)
        for account in all.sorted() {
            if account.hasSuffix(repairSuffix) {
                // 원래 키가 함께 있으면 흔적은 사본이라 건너뛴다. 혼자 남았으면 값이 흔적에만 있을 수 있어 실패로 세어 삭제 안내를 막는다.
                if all.contains(String(account.dropLast(repairSuffix.count))) {
                    repairs.append(account)
                } else {
                    unusable.append(KeyFailure(account: account, reason: .orphanRepair))
                }
                continue
            }
            guard let host = try? HostName(normalizing: account) else {
                unusable.append(KeyFailure(account: account, reason: .invalidHost))
                continue
            }
            let key = PlannedKey(account: account, fieldNames: [WebDefaults.usernameField, WebDefaults.passwordField])
            items.append(PlannedItem(path: host.value, name: host.value, environment: "", destination: .web(host: host), keys: [key]))
        }
        return ImportPlan(origin: .previousApp, items: items, unusableKeys: unusable, pendingAccounts: Set(pendingAccounts).sorted(),
                          repairAccounts: repairs)
    }

    /// 미리보기: 키 이름만 읽어 계획을 세운다. 값은 읽지 않는다.
    public static func plan(_ origin: ImportOrigin, source: KeychainItemSource) throws -> ImportPlan {
        switch origin {
        case .service(let raw):
            let service = raw.trimmingCharacters(in: .whitespaces)
            guard !service.isEmpty else { throw Rejection.emptyService }
            guard service != previousAppService, service != previousAppPendingService else { throw Rejection.previousAppService }
            return plan(service: service, accounts: try source.accountNames(service: service))
        case .previousApp:
            return planPreviousApp(accounts: try source.accountNames(service: previousAppService),
                                   pendingAccounts: try source.accountNames(service: previousAppPendingService))
        }
    }

    /// 옮기기: 키 이름을 다시 읽어 계획을 새로 세우고(미리보기 뒤 바뀐 키도 센다), 화면에서 고친 환경을 항목 경로로 이어받는다.
    /// 금고를 한 번 열어 같은 환경 · 이름의 항목은 값을 읽지 않고 건너뛰고, 나머지는 값을 읽어 한 번에 저장한다.
    /// 키 하나가 거부 · 실패하면 그 항목만 옮기지 않고 나머지는 계속한다.
    public static func run(_ preview: ImportPlan, source: KeychainItemSource, vault: VaultFile) throws -> ImportResult {
        var plan = try self.plan(preview.origin, source: source)
        let environments = Dictionary(preview.items.map { ($0.path, $0.environment) }, uniquingKeysWith: { first, _ in first })
        for index in plan.items.indices {
            if let environment = environments[plan.items[index].path] { plan.items[index].environment = environment }
        }
        return try vault.update { contents in
            var result = ImportResult(service: plan.origin.service)
            result.originalKeys = plan.keyCount
            result.failures = plan.unusableKeys
            result.pendingAccounts = plan.pendingAccounts
            result.repairAccounts = plan.repairAccounts
            result.skippedKeys = plan.repairAccounts.count
            for planned in plan.items {
                let environment = planned.environment.trimmingCharacters(in: .whitespaces)
                if contents.items.contains(where: { $0.environment == environment && $0.name == planned.name }) {
                    result.skippedKeys += planned.keys.count
                    result.skippedItems.append(planned.reference)
                    continue
                }
                switch materialize(planned, origin: plan.origin, source: source) {
                case .failure(let failures):
                    result.failures += failures
                case .success(let draft):
                    do {
                        try contents.save(draft)
                        result.movedKeys += planned.keys.count
                        result.movedFields += draft.item.fields.count
                        result.movedItems.append(planned.reference)
                    } catch let rejection as VaultItem.Rejection {
                        result.failures += planned.keys.map { KeyFailure(account: $0.account, reason: .rejected(rejection)) }
                    }
                }
            }
            return result
        }
    }

    private enum Materialized {
        case success(ItemDraft)
        case failure([KeyFailure])
    }

    /// 값을 읽어 항목을 만든다. 키 하나라도 실패하면 항목을 만들지 않고, 나머지 키는 「다른 키 실패」로 센다.
    private static func materialize(_ planned: PlannedItem, origin: ImportOrigin, source: KeychainItemSource) -> Materialized {
        var fields: [(name: String, value: VaultValue)] = []
        var failed: [KeyFailure] = []
        for key in planned.keys {
            do {
                let data = try source.secretData(service: origin.service, account: key.account)
                fields += try fieldsFrom(data, key: key, origin: origin, planned: planned)
            } catch let reason as KeyFailure.Reason {
                failed.append(KeyFailure(account: key.account, reason: reason))
            } catch let failure as KeychainReadFailure {
                failed.append(KeyFailure(account: key.account, reason: reason(for: failure.status)))
            } catch {
                failed.append(KeyFailure(account: key.account, reason: .readFailed(0)))
            }
        }
        guard failed.isEmpty else {
            let failedAccounts = Set(failed.map(\.account))
            let others = planned.keys.filter { !failedAccounts.contains($0.account) }
            return .failure(failed + others.map { KeyFailure(account: $0.account, reason: .otherKeyFailed) })
        }
        let inputOrder: [VaultItem.InputStep]
        switch origin {
        case .previousApp:
            inputOrder = WebDefaults.inputOrder
        case .service:
            inputOrder = fields.map(\.name).enumerated().flatMap { offset, name -> [VaultItem.InputStep] in
                offset == 0 ? [.field(name: name)] : [.tab, .field(name: name)]
            }
        }
        // 옮긴 값은 칸마다 단독 값이 되고, 용도는 옛 금고를 옮길 때와 같은 규칙으로 고른다(#1485).
        var draft = ItemDraft(item: VaultItem(environment: planned.environment.trimmingCharacters(in: .whitespaces),
                                              name: planned.name, destination: planned.destination, fields: [],
                                              inputOrder: inputOrder))
        for field in fields {
            draft.addField(field.name, purpose: Purpose.inferred(kind: field.value.kind, isSecret: field.value.isSecret,
                                                                 name: field.name), value: field.value)
        }
        return .success(draft)
    }

    private static func fieldsFrom(_ data: Data, key: PlannedKey, origin: ImportOrigin,
                                   planned: PlannedItem) throws -> [(name: String, value: VaultValue)] {
        switch origin {
        case .service:
            guard let text = String(data: data, encoding: .utf8) else { throw KeyFailure.Reason.notText }
            return [(key.fieldNames[0], .text(text, isSecret: true))]
        case .previousApp:
            guard let host = planned.destination.webHost,
                  let entry = try? CredentialEntry(host: host, payloadJSON: data) else { throw KeyFailure.Reason.notCredential }
            return [(WebDefaults.usernameField, .text(entry.username, isSecret: false)),
                    (WebDefaults.passwordField, .text(entry.password, isSecret: true))]
        }
    }

    /// 사람이 대화상자에서 거부 · 취소한 것과 키가 없어진 것을 다른 실패와 나눈다.
    static func reason(for status: Int32) -> KeyFailure.Reason {
        switch status {
        case -128, -25293: return .denied // errSecUserCanceled, errSecAuthFailed
        case -25300: return .missing // errSecItemNotFound
        default: return .readFailed(status)
        }
    }
}

extension KeyFailure.Reason: Error {}
