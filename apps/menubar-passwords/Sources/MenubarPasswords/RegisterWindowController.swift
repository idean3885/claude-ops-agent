import AppKit
import PasswordsCore
import SwiftUI

/// 등록 · 교체 화면의 입력 값. 값은 화면 입력으로만 받는다.
final class RegisterModel: ObservableObject {
    @Published var title = RegisterForm.new.title
    @Published var host = ""
    @Published var hostEditable = true
    @Published var username = ""
    @Published var password = ""
}

/// 등록 윈도우. 팝오버와 같은 카드 구성으로 그린다 (#1426).
final class RegisterWindowController: NSWindowController {
    private let store: CredentialStore
    /// 저장한 뒤 부른다. 그 호스트의 회전 보류를 지운다 (#1422).
    private let saved: (HostName) -> Void
    private let model = RegisterModel()
    /// 「생성」이 쓰는 규칙. 팝오버의 회전과 같은 선택이다 (#1458).
    private let rules: RuleSelection

    init(store: CredentialStore, rules: RuleSelection, saved: @escaping (HostName) -> Void) {
        self.store = store
        self.rules = rules
        self.saved = saved
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let view = RegisterView(model: model,
                                rules: rules,
                                generate: { [weak self] in self?.generate() },
                                save: { [weak self] in self?.save() })
        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        // 창 크기를 내용에 맞춘다. 고정 크기로 두면 여백이 잘리고 칸이 눌렸다 (#1426).
        window.setContentSize(hosting.fittingSize)
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    /// 등록 화면을 채워 보인다. 암호 칸은 언제 열어도 비운다 (#1426).
    func present(_ form: RegisterForm) {
        model.title = form.title
        model.host = form.host
        model.hostEditable = form.hostEditable
        model.username = form.username
        model.password = ""
        window?.title = form.title
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 처음 등록할 때도 새 암호를 앱이 만든다. 웹에서 바꾼 뒤 누르는 저장이 확정이다 (#1422).
    private func generate() {
        model.password = SecretClipboard.copyNewPassword(rule: rules.selected)
    }

    private func save() {
        let host: HostName
        do {
            host = try HostName(normalizing: model.host)
        } catch {
            warn("호스트 이름을 쓸 수 없습니다.", detail: Self.reason(error))
            return
        }
        do {
            try store.put(CredentialEntry(host: host, username: model.username, password: model.password))
            AppLog.result("put", host: host, code: "ok")
            saved(host)
            model.host = ""
            model.username = ""
            model.password = ""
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

/// 등록 · 교체 화면. 팝오버와 같은 여백(14) · 카드(GlassCard) · 글꼴을 쓴다.
private struct RegisterView: View {
    @ObservedObject var model: RegisterModel
    @ObservedObject var rules: RuleSelection
    let generate: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassCard {
                Text(model.hostEditable ? "새 항목" : "등록된 항목의 아이디 · 암호를 바꾼다")
                    .font(.subheadline.weight(.semibold))
                field("호스트") {
                    TextField("login.dev.example.com", text: $model.host)
                        .disabled(!model.hostEditable)
                }
                field("아이디") {
                    TextField("", text: $model.username)
                }
                field("암호") {
                    HStack(spacing: 6) {
                        SecureField("", text: $model.password)
                        Button("생성", action: generate)
                            .help("선택한 생성 규칙으로 새 암호를 만들어 암호 칸과 클립보드에 넣는다 (60초 뒤 지움). 저장하지 않고 닫아도 클립보드에는 남는다")
                    }
                }
                RulePickerRow(selection: rules)
            }
            HStack {
                Spacer()
                Button("저장", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(14)
        .frame(width: 360)
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            content()
        }
    }
}
