import AppKit
import PasswordsCore

/// 등록 윈도우. 값은 화면 입력으로만 받는다.
final class RegisterWindowController: NSWindowController {
    private let store: CredentialStore
    /// 저장한 뒤 부른다. 그 호스트의 회전 보류를 지운다 (#1422).
    private let saved: (HostName) -> Void
    private let hostField = NSTextField()
    private let usernameField = NSTextField()
    private let secretField = NSSecureTextField()

    init(store: CredentialStore, saved: @escaping (HostName) -> Void) {
        self.store = store
        self.saved = saved
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 170),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "항목 등록"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        layout(in: window)
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    private func layout(in window: NSWindow) {
        hostField.placeholderString = "login.dev.example.com"
        let generate = NSButton(title: "생성", target: self, action: #selector(generate))
        generate.toolTip = "새 암호를 만들어 암호 칸과 클립보드에 넣는다 (60초 뒤 지움). 웹에서 바꾼 뒤 저장"
        let secretRow = NSStackView(views: [secretField, generate])
        secretRow.orientation = .horizontal
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "호스트"), hostField],
            [NSTextField(labelWithString: "아이디"), usernameField],
            [NSTextField(labelWithString: "암호"), secretRow],
        ])
        grid.column(at: 1).width = 260
        let save = NSButton(title: "저장", target: self, action: #selector(save))
        save.keyEquivalent = "\r"
        let stack = NSStackView(views: [grid, save])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        window.contentView = stack
    }

    /// 처음 등록할 때도 새 암호를 앱이 만든다. 웹에서 바꾼 뒤 누르는 저장이 확정이다 (#1422).
    @objc private func generate() {
        secretField.stringValue = SecretClipboard.copyNewPassword()
    }

    @objc private func save() {
        let host: HostName
        do {
            host = try HostName(normalizing: hostField.stringValue)
        } catch {
            warn("호스트 이름을 쓸 수 없습니다.", detail: Self.reason(error))
            return
        }
        do {
            try store.put(CredentialEntry(host: host, username: usernameField.stringValue, password: secretField.stringValue))
            AppLog.result("put", host: host, code: "ok")
            saved(host)
            hostField.stringValue = ""
            usernameField.stringValue = ""
            secretField.stringValue = ""
            window?.close()
        } catch {
            let code = LogCode(error: error)
            AppLog.result("put", host: host, code: code)
            warn("저장하지 못했습니다.", detail: code.text)
        }
    }

    private func warn(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    private static func reason(_ error: Error) -> String {
        switch error as? HostName.Rejection {
        case .empty: return "비어 있습니다."
        case .nonASCII: return "ASCII 가 아닌 글자가 있습니다."
        case .containsWhitespace: return "공백이 있습니다."
        case .containsScheme: return "https:// 같은 스킴을 빼고 호스트 이름만 넣어 주세요."
        case .containsPath: return "경로(/ 뒤)를 빼고 호스트 이름만 넣어 주세요."
        case .invalidPort: return "포트는 호스트 이름 뒤에 :1~65535 로 하나만 붙여 주세요."
        case .invalidLabel: return "호스트 이름은 영문 · 숫자 · 하이픈을 점으로 이은 형태여야 합니다."
        case nil: return "알 수 없는 오류"
        }
    }
}
