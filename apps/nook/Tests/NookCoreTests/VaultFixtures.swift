import CryptoKit
import Foundation
@testable import NookCore

/// 테스트 항목. 값은 fixtureValue 로만 만든다.
func webItem(_ host: String = "login.dev.example.com", environment: String = "dev", name: String = "콘솔",
             password: String = fixtureValue(1)) throws -> VaultItem {
    VaultItem(environment: environment, name: name, destination: .web(host: try HostName(normalizing: host)),
              fields: [.init(name: "아이디", value: "dummy-user", isSecret: false),
                       .init(name: "암호", value: password, isSecret: true)],
              inputOrder: WebDefaults.inputOrder)
}

func toolItem(bundleID: String, environment: String = "dev", name: String) -> VaultItem {
    VaultItem(environment: environment, name: name, destination: .tool(bundleID: bundleID, displayName: "도구"),
              fields: [.init(name: "토큰", value: fixtureValue(7), isSecret: true)],
              inputOrder: [.field(name: "토큰"), .enter])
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
    private(set) var uses = 0
    private(set) var made = 0
    /// 지문 확인마다 보인 이유 문구. nil 은 기본 문구다.
    private(set) var reasons: [String?] = []
    /// 지문 확인 단계의 실패(취소 · 사용 불가)를 흉내 낸다.
    var failure: EnclaveFailure?

    func makeKey() throws -> EnclaveKey {
        let key = P256.KeyAgreement.PrivateKey()
        known.insert(key.rawRepresentation)
        made += 1
        return EnclaveKey(keyData: key.rawRepresentation, publicKey: key.publicKey)
    }

    func sharedSecret(keyData: Data, with peer: P256.KeyAgreement.PublicKey, reason: String?) throws -> SharedSecret {
        uses += 1
        reasons.append(reason)
        if let failure { throw failure }
        guard known.contains(keyData) else { throw EnclaveFailure.invalidated }
        return try P256.KeyAgreement.PrivateKey(rawRepresentation: keyData).sharedSecretFromKeyAgreement(with: peer)
    }

    func invalidateAll() { known.removeAll() }
}

/// 차례대로 늘리는 시계.
final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}
