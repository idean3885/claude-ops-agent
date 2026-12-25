import AppKit
import NookCore
import NookUI
import SwiftUI

/// 금고 열쇠 화면의 상태. 새 복구 코드는 처음 설정 화면에서만 담고, 창을 닫으면 버린다.
final class VaultKeyModel: ObservableObject {
    enum Screen: Equatable {
        /// 금고가 없다: 새 금고 · 백업에서 복구 중 고른다.
        case start
        /// 새 복구 코드를 한 번 보인다. 보관했다는 확인 뒤에 금고를 쓴다.
        case newCode(String)
        /// 지문 목록이 바뀌어 잠겼다: 복구 코드로 연다.
        case recover
        /// Touch ID 만으로 여는 키인데 지금 Touch ID 를 쓸 수 없다(덮개 닫힘 등): 덮개를 열거나 복구 코드로 연다 (#1552).
        /// keepsTouchIDOnly 는 사람이 「Touch ID 만」을 고른 금고다. 아니면 이전 금고라 복구 코드로 열면 기본 방식으로 옮긴다.
        case withoutTouchID(TouchIDBlock, keepsTouchIDOnly: Bool)
        /// 새 기기: 백업 파일 + 복구 코드.
        case restore
        /// 보관한 코드가 이 금고의 것인지만 본다. 금고를 열거나 바꾸지 않는다.
        case check
    }

    @Published var screen = Screen.start
    @Published var hasStoredCode = false
    @Published var copiedCode = false
    @Published var typedCode = ""
    @Published var backupFileName: String?
    @Published var message: String?
    /// 코드가 맞는 것을 확인했다.
    @Published var confirmed = false
    /// 틀린 코드를 낸 횟수. 늘 때마다 입력란이 흔들린다.
    @Published var mistakes = 0
}

/// 처음 설정 · 지문 변경 복구 · 백업 복원 창 (docs/design/secrets.md 「흐름」).
/// 복구 코드는 한 번만 보이고 사람이 다른 곳에 보관한다. 복사는 SecretClipboard 로만 하고 60초 뒤 지운다.
final class VaultKeyWindowController: NSWindowController, NSWindowDelegate {
    private let vault: VaultFile
    private let lock: VaultLock
    private let model = VaultKeyModel()
    private var sizing: WindowSizing?
    private var newVault: VaultLock.NewVault?
    private var backupData: Data?
    /// 금고를 쓰거나 다시 감싼 뒤 부른다. 앱은 팝오버 상태를 새로 읽는다.
    var onFinish: (() -> Void)?

    init(vault: VaultFile, lock: VaultLock) {
        self.vault = vault
        self.lock = lock
        let window = GlassWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Nook 금고"
        super.init(window: window)
        window.delegate = self
        let view = VaultKeyView(model: model, sizing: { [weak self] in self?.sizing }, actions: .init(
            startNew: { [weak self] in self?.startNew() },
            startRestore: { [weak self] in self?.show(.restore) },
            copyCode: { [weak self] in self?.copyCode() },
            confirmNew: { [weak self] in self?.confirmNew() },
            chooseBackup: { [weak self] in self?.chooseBackup() },
            submitCode: { [weak self] in self?.submitCode() }
        ))
        window.setGlassContent(view)
        sizing = WindowSizing(window, key: "vaultKeyWindowSize", width: 440, minimum: CGSize(width: 400, height: 180))
    }

    required init?(coder: NSCoder) { nil }

    /// 금고가 없으면 시작 화면, 지문 목록이 바뀌었으면 복구 코드 화면을 연다.
    func present() {
        present(vault.exists ? .recover : .start)
    }

    /// 지금 Touch ID 를 쓸 수 없어 금고를 열지 못했다. 이미 이 화면이면 입력 중인 코드를 지우지 않는다.
    func presentWithoutTouchID(_ cause: TouchIDBlock) {
        let keepsTouchIDOnly = (try? lock.policy(vault)) == .touchIDOnly
        if window?.isVisible == true, model.screen == .withoutTouchID(cause, keepsTouchIDOnly: keepsTouchIDOnly) {
            window?.makeKeyAndOrderFront(nil)
            return
        }
        present(.withoutTouchID(cause, keepsTouchIDOnly: keepsTouchIDOnly))
    }

    /// 금고 설정의 「복구 코드 확인」.
    func presentCheck() {
        present(.check)
    }

    private func present(_ screen: VaultKeyModel.Screen) {
        show(screen)
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize { sizing?.allowed(frameSize) ?? frameSize }

    func windowWillClose(_ notification: Notification) {
        forget()
    }

    private func show(_ screen: VaultKeyModel.Screen) {
        model.screen = screen
        model.message = nil
        model.confirmed = false
        model.typedCode = ""
        model.hasStoredCode = false
        model.copiedCode = false
        sizing?.prepare()
        window?.center()
        window?.moveToFocusedScreen()
    }

    /// 처음 설정 1단계: 키 · 코드를 만들어 코드만 보인다. 아직 아무것도 쓰지 않는다.
    private func startNew() {
        do {
            let prepared = try lock.prepareNewVault()
            newVault = prepared
            show(.newCode(prepared.recoveryCode.grouped))
        } catch {
            AppLog.result("vault-prepare", host: nil, code: LogCode(error: error))
            model.message = Self.reason(error)
        }
    }

    /// 처음 설정 2단계: 보관했다고 확인한 뒤에만 금고를 쓴다.
    private func confirmNew() {
        guard model.hasStoredCode, let prepared = newVault else { return }
        do {
            try lock.create(vault, prepared)
            AppLog.result("vault-create", host: nil, code: "ok")
            finish()
        } catch {
            AppLog.result("vault-create", host: nil, code: LogCode(error: error))
            model.message = Self.reason(error)
        }
    }

    private func copyCode() {
        guard let newVault else { return }
        SecretClipboard.copyRecoveryCode(newVault.recoveryCode)
        AppLog.result("recovery-code-copy", host: nil, code: "ok")
        model.copiedCode = true
    }

    private func chooseBackup() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "백업 폴더의 금고 사본을 고른다. 이름과 확장자는 상관없다"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            backupData = try Data(contentsOf: url)
            model.backupFileName = url.lastPathComponent
            model.message = nil
        } catch {
            AppLog.result("vault-backup-open", host: nil, code: LogCode(error: error))
            model.message = "백업 파일을 읽지 못했습니다."
        }
    }

    /// 복구 코드로 연다. 지문 변경이면 지금 금고를, 새 기기면 백업 사본을 새 보안 칩 키로 다시 감싼다.
    private func submitCode() {
        if model.screen == .check {
            checkCode()
            return
        }
        let restoring = model.screen == .restore
        do {
            let code = try RecoveryCode(parsing: model.typedCode)
            if restoring {
                guard let backupData else {
                    model.message = "백업 파일을 먼저 고르세요."
                    return
                }
                try lock.restore(vault, backup: backupData, code: code)
                AppLog.result("vault-restore", host: nil, code: "ok")
            } else {
                try lock.recover(vault, code: code)
                AppLog.result("vault-recover", host: nil, code: "ok")
            }
            finish()
        } catch {
            if restoring {
                AppLog.result("vault-restore", host: nil, code: LogCode(error: error))
            } else {
                AppLog.result("vault-recover", host: nil, code: LogCode(error: error))
            }
            reject(error)
        }
    }

    /// 사유를 보이고, 코드가 틀렸을 때만 입력란을 흔든다. 파일 · Touch ID 문제는 다시 입력해도 풀리지 않는다.
    private func reject(_ error: Error) {
        model.message = Self.reason(error)
        if error is RecoveryCode.Failure || error as? KeySlots.Failure == .wrongRecoveryCode { model.mistakes += 1 }
    }

    /// 맞는지만 알린다. 맞으면 입력한 코드를 화면에서 바로 지운다.
    private func checkCode() {
        model.message = nil
        model.confirmed = false
        do {
            let code = try RecoveryCode(parsing: model.typedCode)
            guard try lock.matches(vault, code: code) else { throw KeySlots.Failure.wrongRecoveryCode }
            model.confirmed = true
            model.typedCode = ""
            AppLog.result("recovery-code-check", host: nil, code: "ok")
        } catch {
            AppLog.result("recovery-code-check", host: nil, code: LogCode(error: error))
            reject(error)
        }
        sizing?.prepare()
    }

    private func finish() {
        forget()
        window?.close()
        onFinish?()
    }

    /// 화면에 남은 코드 · 입력 · 백업 사본을 버린다.
    private func forget() {
        newVault = nil
        backupData = nil
        model.screen = .start
        model.typedCode = ""
        model.hasStoredCode = false
        model.copiedCode = false
        model.backupFileName = nil
        model.message = nil
        model.confirmed = false
    }

    private static func reason(_ error: Error) -> String {
        switch error {
        case RecoveryCode.Failure.malformed, KeySlots.Failure.wrongRecoveryCode:
            return "복구 코드가 일치하지 않습니다."
        case KeySlots.Failure.missingSlot, KeySlots.Failure.malformedSlot, VaultFile.Failure.notVault,
             VaultFile.Failure.unreadable:
            return "금고 파일이 아니거나 손상됐습니다."
        case VaultFile.Failure.unsupportedVersion:
            return "더 새로운 Nook 에서 저장한 금고입니다. Nook 을 업데이트한 뒤 다시 하세요."
        case VaultFile.Failure.migrationCopyFailed:
            return "이전 금고의 사본을 만들지 못해 저장하지 않았습니다. 디스크 공간을 확인한 뒤 다시 하세요."
        case VaultFile.Failure.alreadyExists:
            return "이미 금고가 있습니다. 지금 금고를 덮어쓰지 않습니다."
        case EnclaveFailure.touchIDUnavailable(let cause):
            return "지금 Touch ID 를 쓸 수 없습니다. \(cause.text)"
        case EnclaveFailure.unavailable:
            return "보안 칩을 쓸 수 없습니다. 시스템 설정에서 로그인 암호 · Touch ID 가 켜져 있는지 확인한 뒤 다시 하세요."
        default:
            return "실패했습니다 (\(LogCode(error: error).text))."
        }
    }
}

private struct VaultKeyActions {
    let startNew: () -> Void
    let startRestore: () -> Void
    let copyCode: () -> Void
    let confirmNew: () -> Void
    let chooseBackup: () -> Void
    let submitCode: () -> Void
}

/// 금고 열쇠 화면. 팝오버 · 등록 화면과 같은 토큰 · 카드(GlassCard)를 쓴다.
private struct VaultKeyView: View {
    @ObservedObject var model: VaultKeyModel
    let sizing: () -> WindowSizing?
    let actions: VaultKeyActions

    var body: some View {
        ResizableContent(sizing) {
            VStack(alignment: .leading, spacing: Space.section) {
                switch model.screen {
                case .start: start
                case .newCode(let code): newCode(code)
                case .recover: codeEntry(restoring: false)
                case .withoutTouchID(let cause, let keepsTouchIDOnly): withoutTouchID(cause, keepsTouchIDOnly)
                case .restore: codeEntry(restoring: true)
                case .check: codeCheck
                }
                if model.confirmed {
                    Label("이 금고의 복구 코드가 맞습니다.", systemImage: "checkmark.circle")
                        .textStyle(.success)
                }
                if let message = model.message {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .textStyle(.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    private var start: some View {
        GlassCard {
            SectionTitle("금고가 없습니다")
            Text("새 금고는 Touch ID 또는 Mac 암호로 열립니다. 금고 설정에서 「Touch ID 만으로 열기」로 올릴 수 있습니다. 기기를 바꿀 때는 복구 코드로 엽니다.")
                .textStyle(.note)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("새 금고 만들기", action: actions.startNew)
                    .buttonKind(.secondary)
                Button("백업에서 복구", action: actions.startRestore)
                    .buttonKind(.secondary)
            }
        }
    }

    private func newCode(_ code: String) -> some View {
        GlassCard {
            SectionTitle("복구 코드를 보관하세요")
            Text(code)
                .textStyle(.codeLarge)
                .textSelection(.disabled)
                .padding(.vertical, Space.tight)
            HStack(spacing: Space.group) {
                Button("복사", action: actions.copyCode)
                    .buttonKind(.secondary)
                    .help("클립보드에 복사합니다. 클립보드 기록 앱이 저장하지 않게 숨김 표시를 달고 60초 뒤 지웁니다")
                Text(model.copiedCode ? "복사했습니다. 60초 뒤 클립보드에서 지웁니다" : "암호 앱처럼 이 맥이 고장 나도 열 수 있는 곳에 보관하세요")
                    .textStyle(.note)
            }
            Text("이 화면을 닫으면 다시 볼 수 없습니다. 등록된 지문이 바뀌거나 기기를 바꿀 때 이 코드와 백업 파일로 금고를 엽니다. 둘을 함께 잃으면 금고를 열 수 없습니다.")
                .textStyle(.note)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("보관했습니다", isOn: $model.hasStoredCode)
            HStack {
                Spacer()
                Button("금고 만들기", action: actions.confirmNew)
                    .disabled(!model.hasStoredCode)
                    .buttonKind(.primary)
            }
        }
    }

    private var codeCheck: some View {
        GlassCard {
            SectionTitle("복구 코드 확인")
            Text("보관한 코드가 이 금고의 것인지 확인합니다. 금고를 열거나 바꾸지 않고, 입력한 코드는 저장하지 않습니다.")
                .textStyle(.note)
                .fixedSize(horizontal: false, vertical: true)
            codeField
            HStack {
                Spacer()
                Button("확인", action: actions.submitCode)
                    .disabled(model.typedCode.isEmpty)
                    .buttonKind(.primary)
            }
        }
    }

    private var codeField: some View {
        SecretField("복구 코드", text: $model.typedCode, mistakes: model.mistakes)
    }

    private func withoutTouchID(_ cause: TouchIDBlock, _ keepsTouchIDOnly: Bool) -> some View {
        GlassCard {
            SectionTitle("지금 Touch ID 를 쓸 수 없습니다")
            Text(cause.text)
                .textStyle(.emphasis)
                .fixedSize(horizontal: false, vertical: true)
            Text(keepsTouchIDOnly
                 ? "이 금고는 Touch ID 만으로 엽니다. 지금 열어야 하면 복구 코드로 여세요. 복구 코드로 열어도 Touch ID 만으로 다시 잠급니다."
                 : "이 금고는 이전 방식(Touch ID 만)으로 잠겨 있습니다. Touch ID 나 복구 코드로 한 번 열면, 그 뒤로는 Touch ID 또는 Mac 암호로 열립니다.")
                .textStyle(.note)
                .fixedSize(horizontal: false, vertical: true)
            codeField
            HStack {
                Spacer()
                Button("열기", action: actions.submitCode)
                    .disabled(model.typedCode.isEmpty)
                    .buttonKind(.primary)
            }
        }
    }

    private func codeEntry(restoring: Bool) -> some View {
        GlassCard {
            SectionTitle(restoring ? "백업에서 복구" : "등록된 지문이 바뀌어 금고가 잠겼습니다")
            Text(restoring
                 ? "백업 폴더의 금고 사본과 복구 코드로 열고 이 기기의 보안 칩으로 다시 잠급니다. 인증 방식은 사본에서 고른 것을 그대로 씁니다."
                 : "복구 코드로 열고 지금 등록된 지문의 Touch ID 로 다시 잠급니다. 복구 코드는 그대로 씁니다.")
                .textStyle(.note)
                .fixedSize(horizontal: false, vertical: true)
            if restoring {
                HStack {
                    Button("백업 파일 고르기", action: actions.chooseBackup)
                        .buttonKind(.secondary)
                    Text(model.backupFileName ?? "고르지 않음")
                        .textStyle(.note)
                }
            }
            codeField
            HStack {
                Spacer()
                Button(restoring ? "복구" : "열기", action: actions.submitCode)
                    .disabled(model.typedCode.isEmpty)
                    .buttonKind(.primary)
            }
        }
    }
}
