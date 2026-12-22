import CryptoKit
import XCTest
@testable import NookCore

/// 금고 잠금 (docs/design/secrets.md 「흐름」 처음 설정 · 잠금 해제 · 지문 변경 · 새 기기 복원).
final class VaultLockTests: XCTestCase {
    private var directory: URL!
    private var url: URL!
    private let clock = TestClock()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-lock-\(UUID().uuidString)")
        url = directory.appendingPathComponent("Nook/vault.nook")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeLock(_ enclave: FakeEnclave) -> VaultLock {
        VaultLock(store: enclave, now: { [clock] in clock.now })
    }

    /// 처음 설정을 마친 금고와 그 복구 코드. 항목 하나를 넣어 둔다.
    private func setUp(_ lock: VaultLock, at url: URL, policy: UnlockPolicy = .default) throws -> (VaultFile, RecoveryCode, VaultItem) {
        let vault = VaultFile(url: url, keySource: lock)
        let newVault = try lock.prepareNewVault(policy: policy)
        try lock.create(vault, newVault)
        let draft = try webItem()
        try vault.update { try $0.save(draft) }
        return (vault, newVault.recoveryCode, draft.item)
    }

    // 처음 설정은 복구 코드를 보이는 단계와 쓰는 단계가 나뉜다. 사람이 보관했다고 확인하기 전에는 금고가 생기지 않는다.
    func test_처음_설정은_복구_코드를_보관했다고_확인한_뒤에야_금고를_쓴다() throws {
        let lock = makeLock(FakeEnclave())
        let vault = VaultFile(url: url, keySource: lock)
        let newVault = try lock.prepareNewVault()
        XCTAssertFalse(vault.exists)
        try lock.create(vault, newVault)
        XCTAssertTrue(vault.exists)
        let header = try VaultHeader.split(try vault.read()).header
        XCTAssertEqual(Set(header.wrappedKeys.map(\.kind)), [KeySlots.enclaveOrPasswordKind, KeySlots.recoveryKind])
        XCTAssertNoThrow(try KeySlots.openRecovery(header, code: newVault.recoveryCode))
    }

    // 상황: 지문을 바꾸기 전에, 보관한 코드가 지금 금고의 것인지 본다.
    // 기대: 맞는지만 알려 준다. 확인만으로 금고가 열리거나 바뀌면 코드를 아는 사람이 지문 없이 금고를 쓴다.
    func test_복구_코드가_맞는지_금고를_열거나_바꾸지_않고_확인한다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, code, _) = try setUp(lock, at: url)
        lock.lock()
        let before = try vault.read()
        XCTAssertTrue(try lock.matches(vault, code: code))
        XCTAssertFalse(try lock.matches(vault, code: try RecoveryCode.generate()), "다른 금고에서 받은 코드")
        XCTAssertEqual(lock.state, .locked)
        XCTAssertEqual(enclave.uses, 0)
        XCTAssertEqual(try vault.read(), before)
        // 지문을 바꿔 다시 감싸도 같은 코드가 맞는다.
        try lock.recover(vault, code: code)
        lock.lock()
        XCTAssertTrue(try lock.matches(vault, code: code))
    }

    // 상황: 삭제하고 10분이 지나기 전에 잠긴 금고를, 화면마다 다른 길(조회 · 확인 · 복구 코드)로 다시 연다.
    // 기대: 어느 길로 열어도 정리할 때를 한 번 알린다. 열려 있는 동안 읽는 것은 알리지 않는다. 길 하나가 빠지면 지난 항목이 목록에 다시 보인다 (#1488).
    func test_금고를_어느_길로_열어도_한_번_알린다() throws {
        let lock = makeLock(FakeEnclave())
        let (vault, code, _) = try setUp(lock, at: url)
        var unlocks = 0
        lock.onUnlock = { unlocks += 1 }
        _ = try vault.load()
        XCTAssertEqual(unlocks, 0, "이미 열려 있다")
        let ways: [(String, () throws -> Void)] = [
            ("조회", { _ = try vault.load() }),
            ("변경", { try vault.update { _ in } }),
            ("확인", { try lock.confirm(try vault.readHeader(), reason: "시험") }),
            ("복구 코드", { try lock.recover(vault, code: code) }),
        ]
        for (index, way) in ways.enumerated() {
            lock.lock()
            try way.1()
            XCTAssertEqual(unlocks, index + 1, way.0)
        }
        // 새 금고와 새 기기 복원도 금고가 열린 채로 끝난다.
        let backup = try vault.read()
        for (name, open) in [
            ("새 금고", { (lock: VaultLock, vault: VaultFile) in try lock.create(vault, try lock.prepareNewVault()) }),
            ("복원", { (lock: VaultLock, vault: VaultFile) in try lock.restore(vault, backup: backup, code: code) }),
        ] {
            let other = makeLock(FakeEnclave())
            var opened = 0
            other.onUnlock = { opened += 1 }
            try open(other, VaultFile(url: directory.appendingPathComponent("\(name)/vault.nook"), keySource: other))
            XCTAssertEqual(opened, 1, name)
        }
        lock.lock()
        XCTAssertTrue(try lock.matches(vault, code: code))
        XCTAssertEqual(unlocks, ways.count, "복구 코드 확인은 금고를 열지 않는다")
    }

    // 승인 뒤 15분 동안은 지문을 다시 묻지 않고, 15분이 지나면 다시 묻는다. 쓸 때마다 늘리지 않는다.
    func test_승인_윈도우_15분이_지나면_키를_지우고_다시_지문을_묻는다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, _, _) = try setUp(lock, at: url)
        lock.lock()

        _ = try vault.load()
        XCTAssertEqual(enclave.uses, 1)
        XCTAssertEqual(lock.state, .unlocked(until: clock.now.addingTimeInterval(15 * 60)))
        clock.advance(14 * 60)
        _ = try vault.load()
        XCTAssertEqual(enclave.uses, 1)
        clock.advance(60)
        XCTAssertEqual(lock.state, .locked)
        _ = try vault.load()
        XCTAssertEqual(enclave.uses, 2)
    }

    // 앱이 아무것도 하지 않아도 만료 점검이 메모리의 키를 지운다.
    func test_만료_점검은_15분이_지난_키를_지운다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, _, _) = try setUp(lock, at: url)
        clock.advance(15 * 60)
        lock.expireIfDue()
        enclave.failure = .cancelled
        XCTAssertThrowsError(try vault.load()) { XCTAssertEqual($0 as? EnclaveFailure, .cancelled) }
    }

    // 잠그기 · 종료 · 화면 잠금은 윈도우가 남아 있어도 키를 지운다. 다음 동작은 지문을 다시 묻는다.
    func test_잠그면_윈도우_안이어도_키를_지운다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, _, _) = try setUp(lock, at: url)
        let usesBefore = enclave.uses
        lock.lock()
        XCTAssertEqual(lock.state, .locked)
        _ = try vault.load()
        XCTAssertEqual(enclave.uses, usesBefore + 1)
    }

    // 지문 확인을 취소하면 잠긴 채로 두고 복구 코드 화면으로 보내지 않는다. 다음 동작에서 다시 묻는다.
    func test_지문_확인을_취소하면_잠긴_채이고_복구로_보내지_않는다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, _, _) = try setUp(lock, at: url)
        lock.lock()
        var recoveryAsked = false
        lock.onNeedsRecovery = { recoveryAsked = true }
        enclave.failure = .cancelled
        XCTAssertThrowsError(try vault.load()) { XCTAssertEqual($0 as? EnclaveFailure, .cancelled) }
        XCTAssertEqual(lock.state, .locked)
        XCTAssertFalse(recoveryAsked)
    }

    // Touch ID 만인 금고는 지문 목록이 바뀌면 보안 칩 키가 무효다. 잠긴 채 복구 코드를 요구하고, 코드로 연 뒤 새 보안 칩 키로 다시 감싼다.
    // 다시 감싼 뒤에는 지문으로 열리고 항목이 그대로이며, 보관한 코드와 인증 방식도 그대로다.
    func test_Touch_ID_만인_금고는_지문이_바뀌면_복구_코드로_열어_새_보안_칩_키로_다시_감싼다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, code, item) = try setUp(lock, at: url, policy: .touchIDOnly)
        lock.lock()
        enclave.changeFingerprints()
        var recoveryAsked = false
        lock.onNeedsRecovery = { recoveryAsked = true }

        XCTAssertThrowsError(try vault.load()) { XCTAssertEqual($0 as? EnclaveFailure, .invalidated) }
        XCTAssertTrue(recoveryAsked)
        XCTAssertEqual(lock.state, .needsRecovery)
        let usesAfterInvalid = enclave.uses
        XCTAssertThrowsError(try vault.load()) { XCTAssertEqual($0 as? EnclaveFailure, .invalidated) }
        XCTAssertEqual(enclave.uses, usesAfterInvalid, "무효인 키로 지문을 다시 묻지 않는다")

        XCTAssertThrowsError(try lock.recover(vault, code: try RecoveryCode.generate())) {
            XCTAssertEqual($0 as? KeySlots.Failure, .wrongRecoveryCode)
        }
        XCTAssertEqual(lock.state, .needsRecovery)

        try lock.recover(vault, code: code)
        XCTAssertNotEqual(lock.state, .needsRecovery)
        lock.lock()
        XCTAssertEqual(try vault.load().items, [item])
        XCTAssertEqual(enclave.asked.last, .touchIDOnly)
        XCTAssertEqual(try lock.policy(vault), .touchIDOnly, "복구로 인증 방식이 낮아지지 않는다")
        XCTAssertNoThrow(try KeySlots.openRecovery(try VaultHeader.split(try vault.read()).header, code: code))
    }

    // 상황: 새로 만든 금고(기본)를 쓰다가 맥에 지문을 추가한다.
    // 기대: Touch ID 또는 Mac 암호로 묻고, 지문을 바꿔도 복구 코드 없이 그대로 열린다 (ADR-0061).
    func test_기본_금고는_Touch_ID_또는_Mac_암호로_묻고_지문을_바꿔도_열린다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, _, item) = try setUp(lock, at: url)
        XCTAssertEqual(try lock.policy(vault), .touchIDOrPassword)
        lock.lock()
        enclave.changeFingerprints()
        XCTAssertEqual(try vault.load().items, [item])
        XCTAssertEqual(enclave.asked, [.touchIDOrPassword])
        XCTAssertNotEqual(lock.state, .needsRecovery)
    }

    // 상황: 기본 금고에서 「Touch ID 만」을 켰다가 다시 끈다.
    // 기대: 바꿀 때마다 지금 방식으로 한 번 묻고, 새 방식으로 다시 감싼다. 항목과 복구 코드는 그대로다.
    // 금고가 열려 있어도 묻는다: 열린 화면을 지나가는 사람이 방식을 낮추지 못하게 한다.
    func test_인증_방식을_바꾸면_지금_방식으로_묻고_새_방식으로_다시_감싼다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, code, item) = try setUp(lock, at: url)
        XCTAssertNotEqual(lock.state, .locked, "열린 금고")

        try lock.changePolicy(vault, to: .touchIDOnly, reason: "시험")
        XCTAssertEqual(enclave.asked, [.touchIDOrPassword])
        XCTAssertEqual(try lock.policy(vault), .touchIDOnly)
        lock.lock()
        XCTAssertEqual(try vault.load().items, [item])
        XCTAssertEqual(enclave.asked.last, .touchIDOnly)

        try lock.changePolicy(vault, to: .touchIDOrPassword, reason: "시험")
        XCTAssertEqual(enclave.asked.last, .touchIDOnly, "낮출 때는 Touch ID 로 묻는다")
        XCTAssertEqual(try lock.policy(vault), .touchIDOrPassword)
        XCTAssertTrue(try lock.matches(vault, code: code))

        let uses = enclave.uses
        try lock.changePolicy(vault, to: .touchIDOrPassword, reason: "시험")
        XCTAssertEqual(enclave.uses, uses, "같은 방식이면 묻지 않는다")
    }

    // 상황: 인증 방식을 고르기 전에 만든 금고(Touch ID 만 키)를 새 앱에서 연다.
    // 기대: 지금 키(Touch ID)로 한 번 연 뒤, 더 묻지 않고 기본(Touch ID 또는 Mac 암호)으로 다시 감싼다. 모든 금고가 같은 기본을 쓴다 (ADR-0061).
    // 항목과 복구 코드는 그대로이고, 다음 열기부터 기본 방식으로 묻는다.
    func test_이전_금고는_열린_뒤_묻지_않고_기본_방식으로_옮긴다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, code, item) = try setUp(lock, at: url)
        try writeLegacy(vault, enclave: enclave, lock: lock, code: code)
        lock.lock()

        XCTAssertFalse(try lock.migrateLegacy(vault), "잠겨 있으면 옮기지 않는다")
        XCTAssertEqual(try vault.load().items, [item])
        XCTAssertEqual(enclave.asked, [.touchIDOnly])
        let uses = enclave.uses
        XCTAssertTrue(try lock.migrateLegacy(vault))
        XCTAssertEqual(enclave.uses, uses, "옮길 때 다시 묻지 않는다")
        XCTAssertFalse(try lock.migrateLegacy(vault), "한 번만 옮긴다")

        XCTAssertEqual(try lock.policy(vault), .touchIDOrPassword)
        XCTAssertFalse(try KeySlots.isLegacy(try vault.readHeader()))
        XCTAssertTrue(try lock.matches(vault, code: code))
        lock.lock()
        XCTAssertEqual(try vault.load().items, [item])
        XCTAssertEqual(enclave.asked.last, .touchIDOrPassword)
    }

    // 상황: 이전 금고에서 지문을 바꿔 복구 코드로 연다.
    // 기대: 다시 감쌀 때 기본 방식으로 감싼다. 복구 경로만 이전 방식을 이어 가면 금고마다 기본이 달라진다.
    func test_이전_금고를_복구_코드로_열면_기본_방식으로_감싼다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, code, _) = try setUp(lock, at: url)
        try writeLegacy(vault, enclave: enclave, lock: lock, code: code)
        lock.lock()
        enclave.changeFingerprints()
        XCTAssertThrowsError(try vault.load())
        try lock.recover(vault, code: code)
        XCTAssertEqual(try KeySlots.policy(of: try vault.readHeader()), .touchIDOrPassword)
    }

    // 상황: 덮개를 닫고 외장 모니터로 쓰는 중에 이전 금고(Touch ID 만 키)를 연다.
    // 기대: 사람이 누른 취소와 나눠 「지금 Touch ID 를 쓸 수 없음」을 알린다. 키는 유효해 복구 상태로 바꾸지 않는다.
    // 복구 코드로 열면 기본 방식으로 옮겨, 덮개를 닫은 채로도 다음부터 Mac 암호로 열린다 (#1552).
    // 취소로 묶으면 버튼을 눌러도 아무 일이 없어 이유를 알 수 없다(실측 2026-12-21).
    func test_덮개를_닫아_Touch_ID_를_못_쓰면_알리고_복구_코드로_열면_기본_방식이_된다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, code, item) = try setUp(lock, at: url)
        try writeLegacy(vault, enclave: enclave, lock: lock, code: code)
        lock.lock()
        enclave.touchIDAvailable = false
        var told = 0
        lock.onTouchIDUnavailable = { _ in told += 1 }

        XCTAssertThrowsError(try vault.load()) { XCTAssertEqual($0 as? EnclaveFailure, .touchIDUnavailable(.notReachable)) }
        XCTAssertEqual(told, 1)
        XCTAssertEqual(lock.state, .locked, "키는 유효하다")

        try lock.recover(vault, code: code)
        lock.lock()
        XCTAssertEqual(try vault.load().items, [item], "덮개를 닫은 채 Mac 암호로 열린다")
        XCTAssertEqual(enclave.asked.last, .touchIDOrPassword)
    }

    // 상황: Touch ID 만으로 여는 금고를 덮개 닫힘 · 지문 미등록 · 잠김에서 연다.
    // 기대: 화면이 받는 사유가 실제 사유와 같다. 뭉치면 따라 해도 열리지 않는 안내가 보인다 (#1558).
    func test_Touch_ID_를_못_쓰는_사유를_화면에_그대로_알린다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, _, _) = try setUp(lock, at: url, policy: .touchIDOnly)
        lock.lock()
        enclave.touchIDAvailable = false
        var told: [TouchIDBlock] = []
        lock.onTouchIDUnavailable = { told.append($0) }
        for cause in TouchIDBlock.allCases {
            enclave.touchIDBlock = cause
            XCTAssertThrowsError(try vault.load()) { XCTAssertEqual($0 as? EnclaveFailure, .touchIDUnavailable(cause)) }
        }
        XCTAssertEqual(told, TouchIDBlock.allCases)
    }

    // 상황: 「Touch ID 만으로 열기」를 고른 금고를 덮개를 닫은 채 복구 코드로 연다.
    // 기대: 사람이 고른 방식을 지켜 Touch ID 만으로 다시 잠근다.
    func test_사람이_고른_Touch_ID_만은_복구_코드로_열어도_그대로다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, code, _) = try setUp(lock, at: url, policy: .touchIDOnly)
        lock.lock()
        enclave.touchIDAvailable = false
        XCTAssertThrowsError(try vault.load()) { XCTAssertEqual($0 as? EnclaveFailure, .touchIDUnavailable(.notReachable)) }
        try lock.recover(vault, code: code)
        XCTAssertEqual(try lock.policy(vault), .touchIDOnly)
    }

    // 상황: 「Touch ID 만으로 열기」를 고른 금고를 연다.
    // 기대: 사람이 고른 방식이라 옮기지 않는다.
    func test_사람이_고른_Touch_ID_만은_옮기지_않는다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, _, _) = try setUp(lock, at: url, policy: .touchIDOnly)
        XCTAssertFalse(try lock.migrateLegacy(vault))
        XCTAssertEqual(try lock.policy(vault), .touchIDOnly)
    }

    /// 금고 머리를 인증 방식을 고르기 전 모양(보안 칩 자리 종류 1)으로 바꿔 쓴다. 금고가 열려 있어야 한다.
    private func writeLegacy(_ vault: VaultFile, enclave: FakeEnclave, lock: VaultLock, code: RecoveryCode) throws {
        let source = try vault.read()
        let header = try VaultHeader.split(source).header
        let masterKey = try KeySlots.openRecovery(header, code: code)
        let legacy = VaultHeader(formatVersion: header.formatVersion, wrappedKeys: [
            try KeySlots.sealForEnclave(masterKey, enclaveKey: try enclave.makeKey(policy: .touchIDOnly), kind: KeySlots.enclaveKind),
        ] + header.wrappedKeys.filter { $0.kind == KeySlots.recoveryKind })
        try vault.rewrite(from: source, header: legacy, key: masterKey)
        XCTAssertTrue(try KeySlots.isLegacy(try vault.readHeader()))
    }

    // 상황: 「Touch ID 만」을 끄려다 확인 대화상자를 취소한다.
    // 기대: 금고는 바뀌지 않는다. 확인 없이 방식이 낮아지면 Mac 암호를 아는 사람이 금고를 연다.
    func test_인증_방식_바꾸기를_취소하면_금고가_바뀌지_않는다() throws {
        let enclave = FakeEnclave()
        let lock = makeLock(enclave)
        let (vault, _, _) = try setUp(lock, at: url, policy: .touchIDOnly)
        let before = try vault.read()
        enclave.failure = .cancelled
        XCTAssertThrowsError(try lock.changePolicy(vault, to: .touchIDOrPassword, reason: "시험")) {
            XCTAssertEqual($0 as? EnclaveFailure, .cancelled)
        }
        XCTAssertEqual(try vault.read(), before)
    }

    // 새 기기: 백업 사본 + 복구 코드로 금고를 만들고 그 기기의 보안 칩 키로 다시 감싼다. 항목이 그대로 온다.
    func test_새_기기에서_백업_파일과_복구_코드로_복원하고_새_보안_칩_키로_감싼다() throws {
        let (oldVault, code, item) = try setUp(makeLock(FakeEnclave()), at: url)
        let backup = try oldVault.read()

        let newEnclave = FakeEnclave()
        let newLock = makeLock(newEnclave)
        let newVault = VaultFile(url: directory.appendingPathComponent("other/vault.nook"), keySource: newLock)
        XCTAssertThrowsError(try newLock.restore(newVault, backup: backup, code: try RecoveryCode.generate())) {
            XCTAssertEqual($0 as? KeySlots.Failure, .wrongRecoveryCode)
        }
        XCTAssertFalse(newVault.exists)

        try newLock.restore(newVault, backup: backup, code: code)
        newLock.lock()
        XCTAssertEqual(try newVault.load().items, [item])
        XCTAssertEqual(newEnclave.uses, 1)
    }

    // 금고가 이미 있으면 백업으로 덮어쓰지 않는다. 지금 금고의 최근 변경을 잃는다.
    func test_금고가_있으면_백업으로_덮어쓰지_않는다() throws {
        let lock = makeLock(FakeEnclave())
        let (vault, code, _) = try setUp(lock, at: url)
        let before = try vault.read()
        XCTAssertThrowsError(try lock.restore(vault, backup: before, code: code)) {
            XCTAssertEqual($0 as? VaultFile.Failure, .alreadyExists)
        }
        XCTAssertEqual(try vault.read(), before)
    }
}
