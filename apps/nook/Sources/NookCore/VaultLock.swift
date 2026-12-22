import CryptoKit
import Foundation

/// 금고 잠금 (docs/design/secrets.md 「흐름」 잠금 해제 · 처음 설정 · 지문 변경 · 새 기기 복원).
///
/// 마스터 키는 보안 칩 키(금고의 인증 방식: Touch ID 또는 Mac 암호 · Touch ID 만, ADR-0061) 또는 복구 코드로만 풀고, 푼 뒤 승인 윈도우 15분 동안만 메모리에 둔다.
/// 윈도우는 승인한 시각부터 재고 쓸 때마다 늘리지 않는다. 만료 · 잠그기 · 종료 · 화면 잠금 때 지운다.
/// 지운 키는 참조를 놓아 CryptoKit 이 해제할 때 바이트를 0 으로 덮는다.
public final class VaultLock: MasterKeySource {
    public static let approvalWindow: TimeInterval = 15 * 60

    public enum State: Equatable {
        case locked
        /// 보안 칩 키가 무효다(지문 목록 변경). 복구 코드로만 연다.
        case needsRecovery
        case unlocked(until: Date)
    }

    /// 처음 설정에서 만든 새 금고. 복구 코드를 사람에게 보인 뒤 create 로 쓴다. 쓰기 전에 버리면 아무것도 남지 않는다.
    public struct NewVault {
        public let recoveryCode: RecoveryCode
        let header: VaultHeader
        let masterKey: SymmetricKey
    }

    private let store: EnclaveKeyStore
    private let now: () -> Date
    private let window: TimeInterval
    private var held: (key: SymmetricKey, until: Date)?
    private var invalidated = false
    /// 보안 칩 키가 무효로 확인된 순간 부른다. 앱은 복구 코드 입력 화면을 띄운다.
    public var onNeedsRecovery: (() -> Void)?
    /// Touch ID 만으로 쓰는 키인데 지금 Touch ID 를 쓸 수 없을 때 부른다. 앱은 복구 코드로 여는 화면을 띄운다 (#1552).
    /// 키는 유효하므로 needsRecovery 로 바꾸지 않는다. 덮개를 열면 그대로 Touch ID 로 열린다.
    public var onTouchIDUnavailable: ((TouchIDBlock) -> Void)?
    /// 금고가 열린 순간 부른다(지문 · 복구 코드 · 새 금고). 금고를 여는 화면이 여럿이라, 여는 쪽마다 맡기면 하나를 빠뜨려도 드러나지 않는다.
    /// 여는 도중에 불리므로 받는 쪽은 금고를 바로 읽지 말고 다음 차례로 미룬다.
    public var onUnlock: (() -> Void)?

    public init(store: EnclaveKeyStore, window: TimeInterval = VaultLock.approvalWindow, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.window = window
        self.now = now
    }

    /// 지문을 묻지 않고 지금 상태만 본다.
    public var state: State {
        if invalidated { return .needsRecovery }
        if let held, now() < held.until { return .unlocked(until: held.until) }
        return .locked
    }

    /// 윈도우 안이면 메모리의 키를, 아니면 보안 칩 키로 풀어(지문 확인) 윈도우를 연다.
    public func masterKey(for header: VaultHeader) throws -> SymmetricKey {
        expireIfDue()
        if let held { return held.key }
        return try openWithFingerprint(header, reason: nil)
    }

    /// 윈도우 안이어도 지문을 묻는다. 에이전트의 쓰기 요청 · 인증 방식 저장이 쓴다: 금고가 열려 있어도 사람이 확인한다.
    /// 확인되면 금고 윈도우도 이 시각부터 다시 연다. 잠겨 있었으면 이 한 번으로 금고를 연다.
    public func confirm(_ header: VaultHeader, reason: String) throws {
        expireIfDue()
        _ = try openWithFingerprint(header, reason: reason)
    }

    private func openWithFingerprint(_ header: VaultHeader, reason: String?) throws -> SymmetricKey {
        // 무효가 된 보안 칩 키는 다시 유효해지지 않는다. 지문을 다시 묻지 않고 복구 코드로 보낸다.
        if invalidated {
            onNeedsRecovery?()
            throw EnclaveFailure.invalidated
        }
        do {
            let key = try KeySlots.openEnclave(header, store: store, reason: reason)
            hold(key)
            return key
        } catch EnclaveFailure.invalidated {
            invalidated = true
            onNeedsRecovery?()
            throw EnclaveFailure.invalidated
        } catch EnclaveFailure.touchIDUnavailable(let cause) {
            onTouchIDUnavailable?(cause)
            throw EnclaveFailure.touchIDUnavailable(cause)
        }
    }

    /// 만료됐으면 메모리의 키를 지운다. 앱이 주기적으로 불러 쓰지 않아도 15분 뒤 지워지게 한다.
    public func expireIfDue() {
        if let held, now() >= held.until { self.held = nil }
    }

    /// 잠그기 · 종료 · 화면 잠금.
    public func lock() {
        held = nil
    }

    /// 처음 설정 1단계: 마스터 키 · 보안 칩 키 · 복구 코드를 만들고 두 방식으로 감싼다. 아직 쓰지 않는다.
    /// 새 금고의 인증 방식은 기본(Touch ID 또는 Mac 암호)이다 (ADR-0061).
    public func prepareNewVault(policy: UnlockPolicy = .default,
                                random: (Int) throws -> Data = SecureRandom.bytes) throws -> NewVault {
        let masterKey = SymmetricKey(size: .bits256)
        let code = try RecoveryCode.generate(random: random)
        let header = try KeySlots.header(masterKey: masterKey, enclaveKey: try store.makeKey(policy: policy), policy: policy,
                                         recoveryCode: code, random: random)
        return NewVault(recoveryCode: code, header: header, masterKey: masterKey)
    }

    /// 처음 설정 2단계: 사람이 복구 코드를 보관했다고 확인한 뒤 빈 금고를 쓰고 윈도우를 연다.
    public func create(_ vault: VaultFile, _ newVault: NewVault) throws {
        try vault.create(header: newVault.header, key: newVault.masterKey)
        invalidated = false
        hold(newVault.masterKey)
    }

    /// 지문 변경: 지금 금고를 복구 코드로 풀고 새 보안 칩 키로 다시 감싼다. 복구 코드 자리는 그대로다.
    public func recover(_ vault: VaultFile, code: RecoveryCode) throws {
        try rewrap(vault, source: try vault.read(), code: code)
    }

    /// 새 기기 복원: 금고가 없을 때 백업 사본을 복구 코드로 풀고 이 기기의 새 보안 칩 키로 다시 감싸 쓴다.
    public func restore(_ vault: VaultFile, backup: Data, code: RecoveryCode) throws {
        guard !vault.exists else { throw VaultFile.Failure.alreadyExists }
        try rewrap(vault, source: backup, code: code)
    }

    /// 코드가 이 금고의 것인지만 본다 (#1488). 푼 마스터 키는 바로 버려 금고는 열리지 않고, 파일도 바뀌지 않는다.
    public func matches(_ vault: VaultFile, code: RecoveryCode) throws -> Bool {
        do {
            _ = try KeySlots.openRecovery(try vault.readHeader(), code: code)
            return true
        } catch KeySlots.Failure.wrongRecoveryCode {
            return false
        }
    }

    /// 금고의 인증 방식(사람이 고른 것). 사람에게 묻지 않고 머리만 읽는다.
    public func policy(_ vault: VaultFile) throws -> UnlockPolicy {
        try KeySlots.chosenPolicy(of: try vault.readHeader())
    }

    /// 인증 방식을 고르기 전 금고(종류 1)를 기본 방식(Touch ID 또는 Mac 암호)으로 옮긴다 (ADR-0061).
    /// 모든 금고가 같은 기본을 쓰게 하려는 것이고, 열려 있는 동안에만 메모리의 키로 다시 감싸 사람에게 더 묻지 않는다.
    /// 옮겼으면 true. 잠겨 있거나 이미 옮겼으면 아무것도 바꾸지 않는다.
    @discardableResult
    public func migrateLegacy(_ vault: VaultFile) throws -> Bool {
        expireIfDue()
        guard let held, vault.exists else { return false }
        let source = try vault.read()
        let header = try VaultHeader.split(source).header
        guard try KeySlots.isLegacy(header) else { return false }
        let rewrapped = try KeySlots.replacingEnclave(header, masterKey: held.key, enclaveKey: try store.makeKey(policy: .default),
                                                      policy: .default)
        try vault.rewrite(from: source, header: rewrapped, key: held.key)
        return true
    }

    /// 인증 방식 바꾸기 (ADR-0061). 금고가 열려 있어도 지금 방식으로 한 번 확인받고, 새 방식의 보안 칩 키로 다시 감싼다.
    /// 복구 코드 자리는 그대로다. 이미 그 방식이면 묻지 않고 그대로 둔다.
    public func changePolicy(_ vault: VaultFile, to policy: UnlockPolicy, reason: String) throws {
        let source = try vault.read()
        let header = try VaultHeader.split(source).header
        guard try KeySlots.isLegacy(header) || KeySlots.chosenPolicy(of: header) != policy else { return }
        expireIfDue()
        let masterKey = try openWithFingerprint(header, reason: reason)
        let rewrapped = try KeySlots.replacingEnclave(header, masterKey: masterKey, enclaveKey: try store.makeKey(policy: policy),
                                                      policy: policy)
        try vault.rewrite(from: source, header: rewrapped, key: masterKey)
    }

    /// 다시 감쌀 때 인증 방식은 원래 금고(또는 백업 사본)에서 사람이 고른 것을 둔다. 이전 금고는 기본으로 옮긴다.
    private func rewrap(_ vault: VaultFile, source: Data, code: RecoveryCode) throws {
        let header = try VaultHeader.split(source).header
        let masterKey = try KeySlots.openRecovery(header, code: code)
        let policy = try KeySlots.chosenPolicy(of: header)
        let rewrapped = try KeySlots.replacingEnclave(header, masterKey: masterKey, enclaveKey: try store.makeKey(policy: policy),
                                                      policy: policy)
        try vault.rewrite(from: source, header: rewrapped, key: masterKey)
        invalidated = false
        hold(masterKey)
    }

    private func hold(_ key: SymmetricKey) {
        held = (key, now().addingTimeInterval(window))
        onUnlock?()
    }
}
