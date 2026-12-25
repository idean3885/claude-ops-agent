import CryptoKit
import Foundation
@testable import NookCore

/// 테스트 항목. 값은 fixtureValue 로만 만든다. 필드마다 단독 값을 새로 만든 초안이다.
func webItem(_ host: String = "login.dev.example.com", environment: String = "dev", name: String = "콘솔",
             password: String = fixtureValue(1)) throws -> ItemDraft {
    var draft = ItemDraft(item: VaultItem(environment: environment, name: name,
                                          destination: .web(host: try HostName(normalizing: host)),
                                          fields: [], inputOrder: WebDefaults.inputOrder))
    draft.addField("아이디", purpose: .account, value: .text("dummy-user", isSecret: false))
    draft.addField("암호", purpose: .password, value: .text(password, isSecret: true))
    return draft
}

func toolItem(bundleID: String, environment: String = "dev", name: String) -> ItemDraft {
    var draft = ItemDraft(item: VaultItem(environment: environment, name: name,
                                          destination: .tool(bundleID: bundleID, displayName: "도구"),
                                          fields: [], inputOrder: [.field(name: "토큰"), .enter]))
    draft.addField("토큰", purpose: .secret, value: .text(fixtureValue(7), isSecret: true))
    return draft
}

/// 텍스트 값 하나를 가진 필드 초안을 붙인다. 용도를 정하지 않으면 옛 금고를 옮길 때와 같은 규칙으로 고른다.
extension ItemDraft {
    mutating func addText(_ name: String, _ value: String, isSecret: Bool = true, purpose: Purpose? = nil) {
        addField(name, purpose: purpose ?? Purpose.inferred(kind: .text, isSecret: isSecret, name: name),
                 value: .text(value, isSecret: isSecret))
    }

    mutating func addFile(_ name: String, contents: Data, fileName: String) {
        addField(name, purpose: .fileKey, value: .file(contents: contents, fileName: fileName))
    }
}

/// 심볼릭 링크를 모두 해석한 실제 경로(/var → /private/var). 임시 디렉토리를 실제 경로로 맞출 때 쓴다.
func realPath(_ path: String) -> String {
    guard let resolved = Darwin.realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}

extension VaultContents {
    /// 항목의 그 칸이 참조하는 값. 테스트 대조에만 쓴다.
    func text(_ item: VaultItem?, _ fieldName: String) -> String? {
        item?.field(named: fieldName).flatMap { value(id: $0.valueID)?.content }
    }
}

extension ItemDraft {
    /// 저장할 그 칸의 값: 이번에 넣는 값, 없으면 금고에 있는 참조한 값이다.
    func stored(_ fieldName: String, in contents: VaultContents = VaultContents()) -> VaultValue? {
        guard let field = item.field(named: fieldName) else { return nil }
        return values.last { $0.id == field.valueID } ?? contents.value(id: field.valueID)
    }

    /// 칸 순서대로 저장할 값의 내용.
    func storedValues(in contents: VaultContents = VaultContents()) -> [String?] {
        item.fields.map { stored($0.name, in: contents)?.content }
    }
}

/// 초안들을 차례로 저장한 금고 본문.
func vaultContents(_ drafts: ItemDraft...) throws -> VaultContents {
    var contents = VaultContents()
    for draft in drafts { try contents.save(draft) }
    return contents
}

/// 메모리 안 마스터 키. 보안 칩 · 키체인을 거치지 않는다.
final class FixedKeySource: MasterKeySource {
    let key: SymmetricKey
    var failure: Error?

    init(key: SymmetricKey = SymmetricKey(size: .bits256)) { self.key = key }

    func masterKey(for header: VaultHeader) throws -> SymmetricKey {
        if let failure { throw failure }
        return key
    }
}

/// 처음 설정을 거친 금고. 머리 자리는 비워 둔다(자리는 VaultLock 테스트가 본다).
/// 백업 사본 이름은 복구 코드 자리로 정해지므로 백업 테스트는 recoverySlotHeader() 를 넘긴다.
func setUpVault(at url: URL, keys: FixedKeySource = FixedKeySource(), backup: VaultBackup? = nil,
                header: VaultHeader = VaultHeader()) throws -> VaultFile {
    let vault = VaultFile(url: url, keySource: keys, backup: backup)
    try vault.create(header: header, key: keys.key)
    return vault
}

/// 복구 코드 자리 하나를 가진 머리. 자리 바이트는 무작위라 부를 때마다 다른 금고다.
func recoverySlotHeader() -> VaultHeader {
    VaultHeader(wrappedKeys: [.init(kind: KeySlots.recoveryKind, data: Data((0..<48).map { _ in UInt8.random(in: 0...255) }))])
}

/// 메모리 안 보안 칩. 만든 키만 기억하고, 지문 변경(invalidateAll)이면 이전 키를 모두 무효로 본다.
/// 다른 인스턴스(다른 기기)는 이 인스턴스의 키를 모른다.
final class FakeEnclave: EnclaveKeyStore {
    private var known: Set<Data> = []
    /// 키마다 만들 때 정한 인증 방식. 다른 방식으로 쓰면 실패한다(칩의 접근 제어는 만들 때 고정된다).
    private var policies: [Data: UnlockPolicy] = [:]
    /// 확인마다 쓴 인증 방식.
    private(set) var asked: [UnlockPolicy] = []
    private(set) var uses = 0
    private(set) var made = 0
    /// 지문 확인마다 보인 이유 문구. nil 은 기본 문구다.
    private(set) var reasons: [String?] = []
    /// 지문 확인 단계의 실패(취소 · 사용 불가)를 흉내 낸다.
    var failure: EnclaveFailure?
    /// 덮개를 닫은 것처럼 Touch ID 를 쓸 수 없다. Touch ID 만 키는 묻지 못하고, 기본 키는 Mac 암호로 열린다.
    var touchIDAvailable = true
    /// touchIDAvailable 이 false 일 때의 사유.
    var touchIDBlock = TouchIDBlock.notReachable

    func makeKey(policy: UnlockPolicy) throws -> EnclaveKey {
        let key = P256.KeyAgreement.PrivateKey()
        known.insert(key.rawRepresentation)
        policies[key.rawRepresentation] = policy
        made += 1
        return EnclaveKey(keyData: key.rawRepresentation, publicKey: key.publicKey)
    }

    func makeKey() throws -> EnclaveKey { try makeKey(policy: .default) }

    func sharedSecret(keyData: Data, with peer: P256.KeyAgreement.PublicKey, policy: UnlockPolicy, reason: String?) throws -> SharedSecret {
        uses += 1
        reasons.append(reason)
        asked.append(policy)
        if let failure { throw failure }
        if policy == .touchIDOnly, !touchIDAvailable { throw EnclaveFailure.touchIDUnavailable(touchIDBlock) }
        guard known.contains(keyData), policies[keyData] == policy else { throw EnclaveFailure.invalidated }
        return try P256.KeyAgreement.PrivateKey(rawRepresentation: keyData).sharedSecretFromKeyAgreement(with: peer)
    }

    /// 지문 변경: Touch ID 만인 키만 무효가 된다. Touch ID 또는 Mac 암호 키는 지문 목록에 묶이지 않는다.
    func changeFingerprints() { known = known.filter { policies[$0] != .touchIDOnly } }

    /// 다른 기기처럼 모든 키를 잃는다.
    func invalidateAll() { known.removeAll() }
}

/// 차례대로 늘리는 시계.
final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

/// 지금 본문을 스키마 버전 2 ~ 4 의 모양으로 바꾼 것. 이름이 바뀐 키를 이전 이름으로 두고, 그때 없던 키는 뺀다. 버전 2 의 값에는 이름이 없다.
/// 실제 이전 코드가 쓴 본문은 VaultMigrationTests 가 본다.
func olderBody(_ contents: VaultContents, version: Int) throws -> [String: Any] {
    func renamed(_ object: [String: Any], _ keys: [String: String?]) -> [String: Any] {
        var object = object
        for (key, old) in keys {
            let value = object.removeValue(forKey: key)
            if let old, let value { object[old] = value }
        }
        return object
    }
    var body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(contents)) as! [String: Any]
    body["formatVersion"] = version
    body["categories"] = nil
    if version == 4 {
        body["tags"] = [Any]()
        return body
    }
    body["pending"] = [Any]()
    body["items"] = (body["items"] as! [[String: Any]]).map { renamed($0, ["categoryID": nil]) }
    body["values"] = (body["values"] as! [[String: Any]]).map { renamed($0, version == 2 ? ["content": "value", "name": nil] : ["content": "value"]) }
    body["registeredPrograms"] = (body["registeredPrograms"] as! [[String: Any]]).map { renamed($0, ["id": "kind"]) }
    return body
}
