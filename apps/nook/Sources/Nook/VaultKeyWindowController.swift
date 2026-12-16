import AppKit
import NookCore
import SwiftUI

/// 금고 열쇠 화면의 상태. 새 복구 코드는 처음 설정 화면에서만 담고, 창을 닫으면 버린다.
final class VaultKeyModel: ObservableObject {
    enum Screen: Equatable {
        /// 금고가 없다: 새 금고 · 백업에서 복구 중 고른다.
        case start
        /// 새 복구 코드를 한 번 보인다. 적었다는 확인 뒤에 금고를 쓴다.
        case newCode(String)
        /// 지문 목록이 바뀌어 잠겼다: 복구 코드로 연다.
        case recover
        /// 새 기기: 백업 파일 + 복구 코드.
        case restore
    }

    @Published var screen = Screen.start
    @Published var wroteDown = false
    @Published var typedCode = ""
    @Published var backupFileName: String?
    @Published var message: String?
}

/// 처음 설정 · 지문 변경 복구 · 백업 복원 창 (DESIGN.md 「흐름」).
/// 복구 코드는 화면에만 보이고 클립보드로 넘기지 않는다. 사람이 종이에 적는다.
final class VaultKeyWindowController: NSWindowController, NSWindowDelegate {
    private let vault: VaultFile
    private let lock: VaultLock
    private let model = VaultKeyModel()
    private var newVault: VaultLock.NewVault?
    private var backupData: Data?
    /// 금고를 쓰거나 다시 감싼 뒤 부른다. 앱은 팝오버 상태를 새로 읽는다.
    var onFinish: (() -> Void)?

    init(vault: VaultFile, lock: VaultLock) {
        self.vault = vault
        self.lock = lock
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Nook 금고"
        super.init(window: window)
        window.delegate = self
        let view = VaultKeyView(model: model, actions: .init(
            startNew: { [weak self] in self?.startNew() },
            startRestore: { [weak self] in self?.show(.restore) },
            confirmNew: { [weak self] in self?.confirmNew() },
            chooseBackup: { [weak self] in self?.chooseBackup() },
            submitCode: { [weak self] in self?.submitCode() }
        ))
        window.contentView = NSHostingView(rootView: view)
    }

    required init?(coder: NSCoder) { nil }

    /// 금고가 없으면 시작 화면, 지문 목록이 바뀌었으면 복구 코드 화면을 연다.
    func present() {
        show(vault.exists ? .recover : .start)
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        forget()
    }

    private func show(_ screen: VaultKeyModel.Screen) {
        model.screen = screen
        model.message = nil
        model.typedCode = ""
        model.wroteDown = false
        if let hosting = window?.contentView {
            hosting.layoutSubtreeIfNeeded()
            window?.setContentSize(hosting.fittingSize)
        }
        window?.center()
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

    /// 처음 설정 2단계: 적었다고 확인한 뒤에만 금고를 쓴다.
    private func confirmNew() {
        guard model.wroteDown, let prepared = newVault else { return }
        do {
            try lock.create(vault, prepared)
            AppLog.result("vault-create", host: nil, code: "ok")
            finish()
        } catch {
            AppLog.result("vault-create", host: nil, code: LogCode(error: error))
            model.message = Self.reason(error)
        }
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
            model.message = Self.reason(error)
        }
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
        model.wroteDown = false
        model.backupFileName = nil
        model.message = nil
    }

    private static func reason(_ error: Error) -> String {
        switch error {
        case RecoveryCode.Failure.malformed:
            return "복구 코드는 A~Z · 2~7 로 된 32글자(4글자씩 8묶음)입니다."
        case KeySlots.Failure.wrongRecoveryCode:
            return "이 금고의 복구 코드가 아닙니다."
        case KeySlots.Failure.missingSlot, KeySlots.Failure.malformedSlot, VaultFile.Failure.notVault,
             VaultFile.Failure.unsupportedVersion, VaultFile.Failure.unreadable:
            return "금고 파일이 아니거나 손상됐습니다."
        case VaultFile.Failure.alreadyExists:
            return "이미 금고가 있습니다. 지금 금고를 덮어쓰지 않습니다."
        case EnclaveFailure.unavailable:
            return "Touch ID(보안 칩)를 쓸 수 없습니다. 시스템 설정에서 지문을 등록한 뒤 다시 하세요."
        default:
            return "실패했습니다 (\(LogCode(error: error).text))."
        }
    }
}

private struct VaultKeyActions {
    let startNew: () -> Void
    let startRestore: () -> Void
    let confirmNew: () -> Void
    let chooseBackup: () -> Void
    let submitCode: () -> Void
}

/// 금고 열쇠 화면. 팝오버 · 등록 화면과 같은 토큰 · 카드(GlassCard)를 쓴다.
private struct VaultKeyView: View {
    @ObservedObject var model: VaultKeyModel
    let actions: VaultKeyActions

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            switch model.screen {
            case .start: start
            case .newCode(let code): newCode(code)
            case .recover: codeEntry(restoring: false)
            case .restore: codeEntry(restoring: true)
            }
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .textStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(Space.screen)
        .frame(width: 440)
    }

    private var start: some View {
        GlassCard {
            SectionTitle("금고가 없습니다")
            Text("새 금고는 Touch ID 로만 열리고, 등록된 지문이 바뀌거나 기기를 바꿀 때는 복구 코드로 엽니다.")
                .textStyle(.note)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("새 금고 만들기", action: actions.startNew)
                Button("백업에서 복구…", action: actions.startRestore)
            }
        }
    }

    private func newCode(_ code: String) -> some View {
        GlassCard {
            SectionTitle("복구 코드를 종이에 적으세요")
            Text(code)
                .textStyle(.codeLarge)
                .textSelection(.disabled)
                .padding(.vertical, Space.tight)
            Text("이 화면을 닫으면 다시 볼 수 없습니다. 등록된 지문이 바뀌거나 기기를 바꿀 때 이 코드와 백업 파일로 금고를 엽니다. 둘을 함께 잃으면 금고를 열 수 없습니다.")
                .textStyle(.note)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("종이에 적었습니다", isOn: $model.wroteDown)
            HStack {
                Spacer()
                Button("금고 만들기", action: actions.confirmNew)
                    .disabled(!model.wroteDown)
                    .buttonKind(.primary)
            }
        }
    }

    private func codeEntry(restoring: Bool) -> some View {
        GlassCard {
            SectionTitle(restoring ? "백업에서 복구" : "등록된 지문이 바뀌어 금고가 잠겼습니다")
            Text(restoring
                 ? "백업 폴더의 금고 사본과 복구 코드로 열고 이 기기의 Touch ID 로 다시 잠급니다."
                 : "복구 코드로 열고 지금 등록된 지문의 Touch ID 로 다시 잠급니다. 복구 코드는 그대로 씁니다.")
                .textStyle(.note)
                .fixedSize(horizontal: false, vertical: true)
            if restoring {
                HStack {
                    Button("백업 파일 고르기…", action: actions.chooseBackup)
                    Text(model.backupFileName ?? "고르지 않음")
                        .textStyle(.note)
                }
            }
            TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", text: $model.typedCode)
                .textStyle(.code)
            HStack {
                Spacer()
                Button(restoring ? "복구" : "열기", action: actions.submitCode)
                    .buttonKind(.primary)
            }
        }
    }
}
