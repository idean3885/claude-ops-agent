import AppKit
import NookCore
import SwiftUI

/// 편집 화면이 고를 거리 (#1485): 등록한 프로그램 · 터널을 열 SSH 자격 증명 항목. 값은 없다.
/// 다른 항목의 값을 가리키는 필드는 조회 화면의 「참조 추가…」가 더한다(#1507). 편집 화면이 열린 채 다른 저장이 겹치지 않게
/// 편집 화면에는 두지 않는다. 편집 화면은 항목 전체를 저장해, 그 사이 더한 필드를 열 때 읽은 필드 목록으로 덮는다.
struct EditContext {
    struct Choice: Identifiable {
        let id: String
        let name: String
    }

    var programs: [Choice] = []
    var sshItems: [(id: UUID, label: String)] = []

    static func make(_ contents: VaultContents, editing: UUID?) -> EditContext {
        EditContext(programs: contents.registeredPrograms.map { Choice(id: $0.kind.rawValue, name: $0.displayName) },
                    sshItems: contents.visibleItems.filter { $0.credentialKind == .ssh && $0.id != editing }
                        .map { ($0.id, ItemLabel.text($0)) })
    }
}

/// 등록 · 편집 화면의 입력 값. 값은 화면 입력으로만 받는다.
final class RegisterModel: ObservableObject {
    @Published var form = RegisterForm.new
    @Published var context = EditContext()
}

/// 등록 · 편집 윈도우. 팝오버와 같은 카드 구성으로 그린다 (#1426, #1466, #1485).
/// 회전도 여기서 한다: 필드마다 「생성」으로 새 값을 넣고 저장이 확정이다 (#1472).
/// 저장할 때 같은 값이 금고에 있으면 「참조로 바꿀까요」를 묻고 Touch ID 를 받아 참조로 바꾼다. 인증 방식을 새로 넣거나 바꿨으면
/// 「이 인증 방식을 저장할까요」로 Touch ID 를 받는다. AI 위임의 쓰기는 켜는 순간 Touch ID 를 받는다.
final class RegisterWindowController: NSWindowController, NSWindowDelegate {
    private let vault: VaultFile
    private let model = RegisterModel()
    /// 「생성」이 쓰는 규칙 (#1458). 생성 버튼 옆 메뉴에서 고른다.
    private let rules: RuleSelection
    /// 저장할 때 고른 파일 키의 원본 경로를 「원본 남음」으로 적는다. 원본을 지울지는 nook run 이 처음 성공한 뒤 묻는다 (#1479).
    private let originals: RemainingOriginals
    /// Touch ID 확인 (금고 잠금의 confirm, 암호 대체 없음). 쓰기 위임 · 참조로 바꾸기 · 인증 방식 저장에 쓴다.
    private let confirmTouchID: (String) throws -> Void
    /// 저장한 뒤 부른다. 앱은 목록을 새로 읽고 조회 화면을 다시 열고, 암호 앱 안내가 있으면 보인다 (#1509).
    var onSaved: ((UUID, PasswordsAppNotice?) -> Void)?
    /// 항목 편집을 저장하지 않고 닫으면 부른다(그 항목 id). 하위 진입은 연 자리(조회 화면)로 돌아간다 (#1507 유저 플로우 4).
    var onCancelled: ((UUID) -> Void)?
    /// 이 편집을 연 조회 화면의 항목. 저장하면 비운다. 새 항목 등록은 조회 화면에서 열지 않아 비어 있다.
    private var returnItemID: UUID?

    init(vault: VaultFile, rules: RuleSelection, originals: RemainingOriginals,
         confirmTouchID: @escaping (String) throws -> Void) {
        self.vault = vault
        self.rules = rules
        self.originals = originals
        self.confirmTouchID = confirmTouchID
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let view = RegisterView(model: model, rules: rules,
                                generate: { [weak self] index in self?.generate(fieldAt: index) },
                                pickFile: { [weak self] in self?.pickFileKey() },
                                requestWrite: { [weak self] adapter, name in self?.requestWrite(adapter, name: name) },
                                save: { [weak self] in self?.save() },
                                sizeChanged: { [weak self] size in self?.requestFit(contentSize: size) })
        let hosting = NSHostingView(rootView: view)
        // 윈도우 크기는 hosting 이 아니라 fit(contentSize:) 이 맞춘다. hosting 에 맡기면 줄을 더할 때 위아래로 함께 커졌다 (#1472).
        hosting.sizingOptions = []
        window.contentView = hosting
        // 창 크기를 내용에 맞춘다. 고정 크기로 두면 여백이 잘리고 입력란이 눌렸다 (#1426).
        // sizingOptions 가 비어 있으면 fittingSize 가 0 이라 윈도우가 보이지 않는다. 첫 크기는 내용 폭으로 두고 높이는 뷰가 알린다.
        window.setContentSize(NSSize(width: RegisterView.width, height: 400))
        window.center()
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    /// 크기 알림을 모아 마지막 값 하나만 반영한다. 한 번의 갱신에서 중간 크기가 먼저 오면
    /// 윈도우가 잠깐 줄었다 돌아오며 흔들렸다 (#1474).
    private var pendingSize: CGSize?
    private func requestFit(contentSize: CGSize) {
        let scheduled = pendingSize != nil
        pendingSize = contentSize
        guard !scheduled else { return }
        DispatchQueue.main.async { [weak self] in self?.applyPendingFit() }
    }

    private func applyPendingFit() {
        guard let size = pendingSize else { return }
        pendingSize = nil
        fit(contentSize: size)
    }

    /// 내용 크기가 바뀌면 윈도우 위쪽 끝을 그대로 두고 아래로만 늘이거나 줄인다. 계산은 WindowFit 이 한다 (#1472).
    private func fit(contentSize: CGSize) {
        guard let window else { return }
        let contentRect = window.contentRect(forFrameRect: window.frame)
        let chrome = CGSize(width: window.frame.width - contentRect.width, height: window.frame.height - contentRect.height)
        guard let frame = WindowFit.topAnchored(current: window.frame, chrome: chrome, content: contentSize) else { return }
        window.setFrame(frame, display: true, animate: false)
    }

    /// 편집 화면을 채워 보인다. 비밀 텍스트 필드 값은 언제 열어도 화면에 내지 않는다 (#1426). 비워 두면 저장 값이 남는다 (#1472).
    func present(_ form: RegisterForm, context: EditContext) {
        model.form = form
        returnItemID = form.editingID
        model.context = context
        window?.title = form.editingID == nil ? "항목 등록" : "항목 편집"
        // 보이기 전에 레이아웃을 끝내고 크기를 맞춘다. 보인 뒤 맞추면 여는 순간 크기가 바뀌어 보였다 (#1474).
        window?.contentView?.layoutSubtreeIfNeeded()
        applyPendingFit()
        showWindow(nil)
        // 편집 화면은 Touch ID 로 금고를 연 직후 뜰 수 있다. 앱을 앞으로 올리지 않으면 확인 뒤 되살아난 다른 앱 뒤에 숨는다 (#1483).
        bringToFront()
    }

    /// 필드 줄의 「생성」: 선택한 규칙으로 새 값을 만들어 그 입력란과 클립보드에 넣는다. 대상에서 바꾼 뒤 누르는 저장이 확정이다 (#1422, #1472).
    private func generate(fieldAt index: Int) {
        guard model.form.fields.indices.contains(index) else { return }
        model.form.fillGenerated(SecretClipboard.copyNewPassword(rule: rules.selected), at: index)
    }

    /// AI 위임 「쓰기 (긴급, 30분 · Touch ID)」를 켠다 (#1483, #1485). Touch ID 를 받아야 켜지고, 거절이면 꺼진 채다.
    /// 확인한 시각부터 30분이고 저장하면 금고에 적용된다. 체크를 누른 갱신이 끝난 뒤 묻는다.
    private func requestWrite(_ adapter: AdapterKind, name adapterName: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let itemName = self.model.form.name.trimmingCharacters(in: .whitespaces)
            let reason = "AI 쓰기 위임 켜기(30분): \(adapterName) · \(itemName.isEmpty ? "새 항목" : itemName)"
            let confirm = self.confirmTouchID
            let granted = self.model.form.requestWrite(for: adapter, confirm: { (try? confirm(reason)) != nil }, now: Date.init)
            if granted {
                AppLog.result("write-grant", host: nil, code: "ok")
            } else {
                AppLog.result("write-grant", host: nil, code: "not-confirmed")
            }
            self.bringToFront()
        }
    }

    /// Touch ID 대화상자가 닫히면 시스템이 앞에 있던 다른 앱을 되살려 이 윈도우가 그 뒤로 숨는다. 확인 뒤에는 다시 앞으로 올린다 (#1483).
    /// 보이는 편집 화면이 고치는 항목. 새 항목이거나 닫혀 있으면 nil (#1507 겹치는 저장 막기).
    var openItemID: UUID? { window?.isVisible == true ? model.form.editingID : nil }

    /// 이미 열린 편집 화면을 앞으로 가져온다.
    func focus() { bringToFront() }

    private func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 「파일 키 추가…」: 로컬 파일 하나를 골라 그 내용을 파일 키 줄로 더한다 (#1479). 경로는 금고에 두지 않고 저장할 때 「원본 남음」 기억(앱 로컬)에만 적는다.
    private func pickFileKey() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "파일 키로"
        panel.message = "PEM 같은 키 파일을 고릅니다. 내용이 금고에 암호화돼 저장되고 백업 사본에도 들어갑니다"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.addFileKey(from: url)
        }
    }

    private func addFileKey(from url: URL) {
        let limitText = ByteCountFormatter.string(fromByteCount: Int64(RegisterForm.fileKeyLimit), countStyle: .file)
        // 큰 파일을 통째로 읽기 전에 크기부터 본다.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > RegisterForm.fileKeyLimit {
            warn("파일 키로 담을 수 없습니다.", detail: "파일이 \(limitText) 보다 큽니다. 키 파일(PEM 등)만 담습니다.")
            return
        }
        do {
            let contents = try Data(contentsOf: url)
            try model.form.addFileKey(contents: contents, fileName: url.lastPathComponent, source: url)
            AppLog.result("file-key-add", host: nil, code: "ok")
        } catch RegisterForm.FileKeyRejection.tooLarge {
            warn("파일 키로 담을 수 없습니다.", detail: "파일이 \(limitText) 보다 큽니다. 키 파일(PEM 등)만 담습니다.")
        } catch {
            AppLog.result("file-key-add", host: nil, code: LogCode(error: error))
            warn("파일을 읽지 못했습니다.", detail: LogCode(error: error).text)
        }
    }

    /// 저장: 항목 검사 → (인증 방식을 새로 넣거나 바꿨으면) Touch ID → (같은 값이 이미 있으면) 「참조로 바꿀까요」 → 금고에 쓴다.
    /// 저장 직후에는 원본을 지울지 묻지 않는다. 고른 파일의 원본 경로를 「원본 남음」으로 적고, 그 키로 nook run 이 처음 성공하면 묻는다 (#1479).
    private func save() {
        let draft: ItemDraft
        do {
            draft = try model.form.build()
        } catch {
            warn("항목을 저장할 수 없습니다.", detail: Self.reason(error))
            return
        }
        if model.form.authSchemeChanged, let scheme = draft.item.authScheme {
            do {
                try confirmTouchID(AuthSchemePrompt.reason(item: draft.item.reference, scheme: scheme))
            } catch {
                bringToFront()
                warn("인증 방식을 저장하지 않았습니다.", detail: "Touch ID 확인을 받지 못했습니다. 다시 저장하면 다시 묻습니다.")
                return
            }
            bringToFront()
        }
        let prompt: ReferencePrompt?
        do {
            prompt = ReferencePrompt.make(draft, in: try vault.load())
        } catch {
            let host = draft.item.destination.webHost
            AppLog.result("save", host: host, code: LogCode(error: error))
            warn("저장하지 못했습니다.", detail: LogCode(error: error).text)
            return
        }
        guard let prompt else {
            commit(draft, references: [])
            return
        }
        askReference(prompt, itemName: draft.item.reference) { [weak self] candidates in
            self?.commit(draft, references: candidates)
        }
    }

    /// 「같은 값이 이미 있습니다. 참조로 바꿀까요」. 문구에는 필드 이름과 쓰는 곳만 있다. 바꾸려면 Touch ID 를 받는다.
    private func askReference(_ prompt: ReferencePrompt, itemName: String, completion: @escaping ([ReferenceCandidate]) -> Void) {
        guard let window else { return completion([]) }
        let alert = NSAlert()
        alert.messageText = ReferencePrompt.message
        alert.informativeText = prompt.lines.joined(separator: "\n")
            + "\n\n바꾸면 값을 복사하지 않고 그 값을 가리킵니다. 그 값을 바꾸면 쓰는 곳 모두에 반영됩니다. Touch ID 를 받습니다."
        alert.addButton(withTitle: "참조로 바꾸기")
        alert.addButton(withTitle: "그대로 저장")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else { return completion([]) }
            do {
                try self.confirmTouchID("참조로 바꾸기: \(itemName)")
                self.bringToFront()
                completion(prompt.candidates)
            } catch {
                self.bringToFront()
                completion([])
            }
        }
    }

    @discardableResult
    private func commit(_ draft: ItemDraft, references: [ReferenceCandidate]) -> Bool {
        let item = draft.item
        let host = item.destination.webHost
        var notice: PasswordsAppNotice?
        do {
            // 줄을 지워 그 항목만 쓰던 값의 마지막 참조가 사라지면 그 「항목 › 필드」를 보이고 확인받는다. 거절이면 쓰지 않는다 (#1507).
            try vault.update { contents in
                let before = contents
                let applied = try contents.applyConfirmingRemoval({ next in
                    try next.save(draft)
                    for candidate in references {
                        try next.useReference(itemID: item.id, fieldName: candidate.fieldName, valueID: candidate.valueID)
                    }
                }, confirm: { names in ValueRemovalConfirm.ask(ValueRemovalNotice.lastReference(names)) })
                guard applied else { throw NotConfirmed() }
                notice = PasswordsAppNotice.make(before: before, after: contents)
            }
            AppLog.result("save", host: host, code: "ok")
        } catch is NotConfirmed {
            AppLog.result("save", host: host, code: "not-confirmed")
            bringToFront()
            return false
        } catch {
            let code = LogCode(error: error)
            AppLog.result("save", host: host, code: code)
            bringToFront()
            warn("저장하지 못했습니다.", detail: Self.reason(error, unknown: code.text))
            return false
        }
        // 「원본 남음」은 금고에서 다시 읽은 항목에 같은 바이트가 있는 파일 키만 적는다. 금고에 없는 키의 원본을 지우자고 하면 키를 잃는다.
        if let contents = try? vault.load(), let stored = contents.item(id: item.id) {
            do {
                try originals.replace(itemID: stored.id, with: model.form.remainingOriginals(stored: stored, in: contents))
            } catch {
                AppLog.result("file-key-original-remember", host: nil, code: LogCode(error: error))
            }
        }
        model.form = .new
        returnItemID = nil
        window?.close()
        onSaved?(item.id, notice)
        return true
    }

    /// 저장 없이 닫혔으면(취소 · 버리기 · 닫기 버튼) 연 조회 화면으로 돌아간다.
    func windowWillClose(_ notification: Notification) {
        guard let id = returnItemID else { return }
        returnItemID = nil
        onCancelled?(id)
    }

    /// 생성한 값을 저장하지 않고 닫으려 하면 묻는다. 대상에서 이미 그 값으로 바꿨다면 닫는 순간 잃는다 (#1472).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.form.hasUnsavedGeneratedValue else { return true }
        let alert = NSAlert()
        alert.messageText = "생성한 새 값이 저장되지 않았습니다."
        alert.informativeText = "대상에서 이미 이 값으로 바꿨다면 버리면 잃습니다."
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "버리기")
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                self.save()
            } else {
                self.model.form = .new
                self.window?.close()
            }
        }
        return false
    }

    private func warn(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    private static func reason(_ error: Error, unknown: String = "알 수 없는 오류") -> String {
        switch error {
        case let rejection as VaultItem.Rejection:
            switch rejection {
            case .emptyName: return "이름을 넣어 주세요."
            case .noFields: return "필드를 하나 이상 넣어 주세요."
            case .emptyFieldName: return "필드 이름을 넣어 주세요."
            case .duplicateFieldName: return "필드 이름이 겹칩니다. 입력 순서가 필드를 이름으로 가리킵니다."
            case .unknownFieldInOrder: return "입력 순서에 없는 필드가 있습니다."
            case .fileFieldInOrder: return "입력 순서에 파일 키가 있습니다. 파일 키는 타이핑하지 않습니다."
            case .invalidEnvironmentName: return "환경 변수 이름은 영문 대문자 · 숫자 · 밑줄이고 숫자로 시작하지 않습니다 (예: API_TOKEN)."
            case .duplicateEnvironmentName: return "두 필드의 환경 변수 이름이 같습니다. 한 값이 다른 값을 덮습니다."
            case .missingEnvironmentName: return "허용 명령이 있으면 모든 필드에 환경 변수 이름이 있어야 합니다. 「직접 지정…」에서 넣거나 필드 이름을 영문으로 바꿔 주세요."
            case .relativeCommandPath: return "허용 명령의 실행 파일은 /usr/bin/curl 처럼 절대 경로로 넣습니다."
            case .missingValue: return "필드가 가리키는 값이 금고에 없습니다."
            case .purposeKindMismatch: return "파일 키 용도의 필드만 파일을 담습니다."
            case .invalidTunnel: return "터널은 SSH 자격 증명 항목 · 원격 호스트 · 포트(1-65535)를 모두 넣어야 하고 자기 자신을 가리킬 수 없습니다."
            }
        case VaultContents.ValueRejection.emptyName:
            return "필드 이름을 넣어 주세요."
        case let rejection as AuthScheme.Rejection:
            switch rejection {
            case .invalidBaseURL: return "인증 방식의 기본 주소는 http · https 로 시작하는 절대 주소입니다."
            case .noPlacements: return "인증 방식에 자리를 하나 이상 넣어 주세요."
            case .emptyName: return "인증 방식 자리의 이름을 넣어 주세요."
            case .invalidHeaderName: return "헤더 이름에 쓸 수 없는 글자가 있습니다."
            case .duplicatePlacement: return "같은 위치 · 같은 이름의 자리가 둘입니다."
            case .unknownPurpose: return "인증 방식 자리가 가리키는 용도의 필드가 없습니다."
            case .ambiguousPurpose: return "인증 방식 자리가 가리키는 용도의 필드가 둘 이상입니다. 필드의 용도를 나눠 주세요."
            case .invalidPrefix: return "헤더 접두는 헤더 자리에만, 줄바꿈 없이 넣습니다."
            }
        default:
            return unknown
        }
    }
}

/// 등록 · 편집 화면 (#1472, #1479, #1483, #1485). 이름 · 종류 · 어댑터 → 필드 → AI 위임 → 인증 방식 · 터널(API) → 메모 → 직접 지정.
/// 「직접 지정…」(마지막 수단 run 의 허용 명령 · 환경 변수 이름)은 맨 뒤에 접어 두고 시트에서 넣는다. 팝오버와 같은 토큰 · 카드를 쓴다.
private struct RegisterView: View {
    @ObservedObject var model: RegisterModel
    @ObservedObject var rules: RuleSelection
    let generate: (Int) -> Void
    let pickFile: () -> Void
    /// 쓰기 체크를 켜려 할 때(어댑터 · 화면 이름). Touch ID 를 받은 뒤 폼에 켠다.
    let requestWrite: (AdapterKind, String) -> Void
    let save: () -> Void
    /// 내용 크기(여백 포함)를 윈도우에 알린다. 윈도우는 위쪽 끝을 고정해 맞춘다 (#1472).
    let sizeChanged: (CGSize) -> Void
    static let width: CGFloat = 520
    /// 메모 입력란 높이. 네댓 줄이 보인다.
    static let memoHeight: CGFloat = 72
    /// 직접 지정 시트의 폭.
    static let commandsSheetWidth: CGFloat = 460
    @State private var editingCommands = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            GlassCard { itemEditor }
            GlassCard { fieldsEditor }
            GlassCard { delegationEditor }
            if model.form.credentialKind == .api || model.form.authSchemeDraft != nil {
                GlassCard { authSchemeEditor }
            }
            if model.form.credentialKind == .api || model.form.tunnel != nil {
                GlassCard { tunnelEditor }
            }
            GlassCard { memoEditor }
            GlassCard { directSummary }
            HStack {
                Spacer()
                Button("저장", action: save)
                    .buttonKind(.primary)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(Space.screen)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { sizeChanged(proxy.size) }
                .onChange(of: proxy.size) { sizeChanged($0) }
        })
        .frame(maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $editingCommands) { commandsSheet }
    }

    // MARK: 항목

    @ViewBuilder
    private var itemEditor: some View {
        SectionTitle(model.form.editingID == nil ? "새 항목" : "항목 편집 · 비워 둔 비밀 필드는 저장된 값 그대로입니다")
        LabeledRow("이름") { TextField("관리 콘솔", text: $model.form.name) }
        LabeledRow("종류") {
            Text(model.form.credentialKind.label)
                .textStyle(.note)
                .help("종류는 필드의 용도로 정해집니다: 파일 키 → SSH, 앱키 · 시크릿 → API, 계정 · 암호 → 로그인")
            Spacer()
        }
        LabeledRow("어댑터") {
            Picker("", selection: adapterBinding) {
                Text("종류대로 (\(model.form.credentialKind.deliveryAdapter.map { AdapterName.of($0) } ?? "단축키 입력만"))").tag("")
                ForEach(adapterChoices) { choice in
                    Text(choice.name).tag(choice.id)
                }
            }
            .labelsHidden()
            .help("에이전트 요청에 쓸 어댑터입니다. 등록한 프로그램은 설정 › 어댑터에서 더합니다")
        }
        if model.form.offersPasswordsApp {
            Toggle("암호 앱에도 있음 (모바일용)", isOn: $model.form.inPasswordsApp)
                .help("Nook 은 macOS 암호 앱을 읽거나 고치지 못합니다. 켜 두면 계정 · 암호를 바꿀 때 암호 앱도 고치라고 알립니다")
        }
    }

    private var adapterBinding: Binding<String> {
        Binding(get: { model.form.adapter?.rawValue ?? "" },
                set: { model.form.adapter = $0.isEmpty ? nil : AdapterKind(rawValue: $0) })
    }

    /// 등록한 프로그램. 저장돼 있던 어댑터가 목록에 없으면(지운 프로그램 등) 그것도 둔다.
    private var adapterChoices: [EditContext.Choice] {
        var choices = model.context.programs
        if let current = model.form.adapter, !choices.contains(where: { $0.id == current.rawValue }) {
            choices.append(.init(id: current.rawValue, name: AdapterName.of(current)))
        }
        return choices
    }

    // MARK: 필드

    @ViewBuilder
    private var fieldsEditor: some View {
        SectionTitle("필드")
        ForEach(model.form.fields.indices, id: \.self) { index in
            fieldRow(index)
        }
        HStack(spacing: Space.row) {
            Button("필드 추가") { model.form.addKey() }
                .buttonKind(.secondary)
            Button("파일 키 추가…", action: pickFile)
                .buttonKind(.secondary)
                .help("PEM 같은 로컬 파일을 골라 그 내용을 파일 키로 담습니다. 어댑터가 실행 동안만 임시 파일로 꺼냅니다")
            Spacer()
        }
        if let notice = rules.notice {
            Label(notice, systemImage: "exclamationmark.triangle")
                .textStyle(.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 필드 한 줄: 위아래 이동 · 이름 · 용도 · 값(텍스트는 입력란과 생성, 파일 키는 파일 이름) · 삭제.
    /// 다른 항목의 값을 가리키는 필드는 조회 화면의 「참조 추가…」가 더한다 (#1507).
    private func fieldRow(_ index: Int) -> some View {
        // 줄을 지운 직후 SwiftUI 가 지운 자리의 바인딩을 한 번 더 읽을 수 있어, 범위를 벗어나면 빈 값으로 둔다.
        let fields = model.form.fields
        let field = fields.indices.contains(index) ? fields[index] : RegisterForm.Row(name: "", value: "", isSecret: false)
        let name = Binding(get: { model.form.fields.indices.contains(index) ? model.form.fields[index].name : "" },
                           set: { model.form.renameField(at: index, to: $0) })
        let value = Binding(get: { model.form.fields.indices.contains(index) ? model.form.fields[index].value : "" },
                            set: { if model.form.fields.indices.contains(index) { model.form.fields[index].value = $0 } })
        let shared = model.form.sharedPlaces(at: index)
        return VStack(alignment: .leading, spacing: Space.tight) {
            HStack(spacing: Space.row) {
                VStack(spacing: Space.hairline) {
                    IconButton("chevron.up", help: "위로") { model.form.moveField(at: index, by: -1) }
                        .disabled(index == 0)
                    IconButton("chevron.down", help: "아래로") { model.form.moveField(at: index, by: 1) }
                        .disabled(index == fields.count - 1)
                }
                TextField(RegisterForm.placeholderName(at: index), text: name)
                    .frame(width: Column.label)
                purposePicker(index, field)
                if field.isFile {
                    fileLabel(index, field)
                    Spacer()
                } else {
                    if field.isSecret {
                        SecureField(model.form.keepsStoredValue(at: index) ? "저장됨 — 바꾸려면 입력" : "", text: value)
                    } else {
                        TextField("", text: value)
                    }
                    IconButton("wand.and.stars", help: "새 값 생성(\(rules.selected.name) 규칙): 이 필드와 클립보드에 넣습니다(60초 뒤 지움). 대상에서 바꾼 뒤 저장") {
                        generate(index)
                    }
                    ruleMenu
                }
                IconButton("minus.circle", help: "필드 삭제 (입력 순서에서도 뺍니다)") { model.form.removeField(at: index) }
            }
            if let notice = model.form.sharedChangeNotice(at: index) {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .textStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Column.label)
            } else if !shared.isEmpty {
                Text("함께 바뀌는 곳: \(ValuePath.summary(shared))")
                    .textStyle(.fine)
                    .help(shared.joined(separator: "\n"))
                    .padding(.leading, Column.label)
            }
            if model.form.pendingFieldIndex == index {
                pendingRow
            }
        }
    }

    /// 용도 선택. 파일 키는 파일을 고른 줄만이라 텍스트 줄에는 없다.
    @ViewBuilder
    private func purposePicker(_ index: Int, _ field: RegisterForm.Row) -> some View {
        if field.isFile {
            Text(Purpose.fileKey.label)
                .textStyle(.note)
                .frame(width: Column.purpose, alignment: .leading)
        } else {
            Picker("", selection: Binding(get: { model.form.purpose(at: index) },
                                          set: { if model.form.fields.indices.contains(index) { model.form.fields[index].purpose = $0 } })) {
                ForEach(RegisterForm.textPurposes, id: \.self) { purpose in
                    Text(purpose.label).tag(purpose)
                }
            }
            .labelsHidden()
            .frame(width: Column.purpose)
            .help("용도: 인증 방식과 어댑터가 이 값을 대상의 어디에 넣을지 정합니다")
        }
    }

    /// 파일 키는 값을 보이지 않는다. 이번에 고른 것은 파일 이름 · 크기, 수정으로 연 것은 「저장됨」이다.
    /// 원본이 아직 이 맥에 남아 있으면 옆에 작게 「원본 남음」을 보인다 (#1479).
    private func fileLabel(_ index: Int, _ field: RegisterForm.Row) -> some View {
        let fileName = field.fileName ?? "파일"
        let size = ByteCountFormatter.string(fromByteCount: Int64(field.fileContents?.count ?? 0), countStyle: .file)
        let text = model.form.isNewlyPicked(at: index) ? "\(fileName) (\(size))" : "저장됨 (\(fileName))"
        return HStack(spacing: Space.row) {
            Label(text, systemImage: "doc")
                .textStyle(.note)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("파일 키는 타이핑 · 복사하지 않고 어댑터가 실행 동안만 임시 파일로 꺼냅니다. 다시 고르지 않으면 그대로 둡니다")
            if model.form.originalRemains(at: index) {
                Text("원본 남음")
                    .textStyle(.fine)
                    .fixedSize()
                    .help("원본 파일이 아직 이 맥에 있습니다. 이 키로 실행이 처음 성공하면 원본을 지울지 묻습니다")
            }
        }
    }

    /// 생성 규칙 선택. 생성 버튼 옆의 작은 메뉴다. 대상이 기본 규칙을 거부할 때만 프리셋을 고른다.
    private var ruleMenu: some View {
        Menu {
            Picker("생성 규칙", selection: $rules.selectedName) {
                ForEach(rules.rules, id: \.name) { rule in
                    Text(rule.name).tag(rule.name)
                }
            }
            .pickerStyle(.inline)
            Text(rules.selected.summary)
        } label: {
            Image(systemName: "chevron.down")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .hoverHighlight()
        .help("생성 규칙: \(rules.selected.name). 프리셋 파일: \(PasswordRules.fileURL.path)")
    }

    /// 이전 회전이 남긴 보류 값. 넣고 저장하면 금고의 보류가 지워진다. 넣지 않고 저장하면 남는다.
    private var pendingRow: some View {
        HStack(spacing: Space.row) {
            if model.form.pendingInserted {
                Text("보류 값을 넣음 · 저장하면 보류를 지웁니다")
                    .textStyle(.note)
            } else {
                Text("보류 값 있음")
                    .textStyle(.badge)
                Button("넣기") { model.form.insertPending() }
                    .buttonKind(.secondary)
                    .help("이전 회전에서 만든 새 값을 이 필드에 넣습니다. 대상에서 그 값으로 바꿨다면 넣고 저장")
            }
        }
        .padding(.leading, Column.label + Space.row)
    }

    // MARK: AI 위임

    /// 어댑터별 위임 (ADR-0053 「결정과 근거」). 「SSH」 · 「API 통신」이 기본 선택지이고, 어댑터를 등록한 프로그램으로 골랐으면 그 이름이 붙는다.
    /// 체크마다 「읽기」(기본 켬) · 「쓰기 (긴급, 30분 · Touch ID)」. 이 항목에서 뜻이 없는 어댑터는 흐리게 둔다.
    @ViewBuilder
    private var delegationEditor: some View {
        HStack(spacing: Space.row) {
            Image(systemName: "sparkles")
            SectionTitle("AI 위임")
        }
        Text("AI 에이전트에게 맡길 범위입니다. 읽기는 기본으로 켜고, 쓰기는 긴급할 때 Touch ID 로 30분만 켭니다. 쓰기는 켜진 동안에도 실행마다 Touch ID 를 받습니다")
            .textStyle(.fine)
            .fixedSize(horizontal: false, vertical: true)
        // 주기는 다시 그리기만 맡는다. 남은 분은 지금 시각으로 잰다(직전 주기 시각으로 재면 켠 직후 31분으로 보인다).
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            VStack(alignment: .leading, spacing: Space.row) {
                ForEach(delegationOptions) { option in
                    delegationRow(option, now: Date())
                }
            }
        }
    }

    private var delegationOptions: [EditContext.Choice] {
        var options = [EditContext.Choice(id: AdapterKind.ssh.rawValue, name: AdapterName.of(.ssh)),
                       EditContext.Choice(id: AdapterKind.api.rawValue, name: AdapterName.of(.api))]
        if let adapter = model.form.adapter, !AdapterRegistration.builtins.contains(where: { $0.kind == adapter }) {
            options.append(.init(id: adapter.rawValue, name: adapterChoices.first { $0.id == adapter.rawValue }?.name ?? adapter.rawValue))
        }
        return options
    }

    @ViewBuilder
    private func delegationRow(_ option: EditContext.Choice, now: Date) -> some View {
        let kind = AdapterKind(rawValue: option.id)
        let applicable = model.form.delegationTargets.contains(kind)
        let delegated = applicable && model.form.isDelegated(kind, at: now)
        Toggle(option.name, isOn: Binding(get: { delegated }, set: { model.form.setDelegated($0, for: kind) }))
            .toggleStyle(.checkbox)
            .disabled(!applicable)
            .help(applicable ? "AI 가 이 항목으로 \(option.name) 요청을 보냅니다" : Self.notApplicable(kind))
        if delegated {
            let minutesLeft = model.form.delegation(for: kind).writeMinutesLeft(at: now)
            HStack(spacing: Space.group) {
                Toggle("읽기", isOn: Binding(get: { model.form.delegation(for: kind).read },
                                           set: { model.form.setRead($0, for: kind) }))
                    .toggleStyle(.checkbox)
                    .help(kind == .api ? "GET · HEAD 요청" : "SSH 의 exec · tunnel 처럼 어댑터가 읽기로 판정한 동작")
                Toggle("쓰기 (긴급, 30분 · Touch ID)", isOn: Binding(get: { minutesLeft != nil },
                                                               set: { $0 ? requestWrite(kind, option.name) : model.form.revokeWrite(for: kind) }))
                    .toggleStyle(.checkbox)
                    .help("켜는 순간 Touch ID 를 받습니다. 30분 뒤 저절로 꺼지고, 켜진 동안에도 쓰기 실행마다 Touch ID 를 받습니다")
                if let minutesLeft {
                    Text("남은 \(minutesLeft)분")
                        .textStyle(.badge)
                }
            }
            .padding(.leading, Space.screen)
        }
    }

    private static func notApplicable(_ kind: AdapterKind) -> String {
        switch kind {
        case .ssh: return "파일 키가 있는 항목만 SSH 위임을 둡니다"
        case .api: return "API 자격 증명(앱키 · 시크릿) 항목이거나 어댑터가 API 통신일 때만 씁니다"
        default: return "어댑터로 고른 프로그램만 위임을 씁니다"
        }
    }

    // MARK: 인증 방식

    @ViewBuilder
    private var authSchemeEditor: some View {
        HStack {
            SectionTitle("인증 방식")
            Spacer()
            if model.form.authSchemeDraft == nil {
                Button("인증 방식 넣기") { model.form.authSchemeDraft = AuthSchemeDraft() }
                    .buttonKind(.secondary)
            } else {
                Button("자리 추가") {
                    model.form.authSchemeDraft?.placements.append(.init(purpose: placementPurposes.first ?? .appKey, location: .header, name: ""))
                }
                .buttonKind(.secondary)
                Button("지우기") { model.form.authSchemeDraft = nil }
                    .buttonKind(.secondary)
            }
        }
        if model.form.authSchemeDraft == nil {
            Text("없으면 에이전트의 첫 요청이 제안하고, 호출이 성공하면 저장할지 묻습니다(Touch ID)")
                .textStyle(.fine)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LabeledRow("기본 주소") {
                TextField("https://api.example.com/v1", text: Binding(get: { model.form.authSchemeDraft?.baseURL ?? "" },
                                                                      set: { model.form.authSchemeDraft?.baseURL = $0 }))
            }
            ForEach((model.form.authSchemeDraft?.placements ?? []).indices, id: \.self) { index in
                placementRow(index)
            }
            Text("용도별 값을 대상 요청의 어디에 어떤 이름으로 넣을지입니다. 값은 여기 넣지 않습니다. 새로 넣거나 바꾸면 저장할 때 Touch ID 를 받습니다")
                .textStyle(.fine)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var placementPurposes: [Purpose] {
        var seen: [Purpose] = []
        for index in model.form.fields.indices where !seen.contains(model.form.purpose(at: index)) {
            seen.append(model.form.purpose(at: index))
        }
        return seen
    }

    private func placementRow(_ index: Int) -> some View {
        func binding<Value>(_ keyPath: WritableKeyPath<AuthScheme.Placement, Value>, _ fallback: Value) -> Binding<Value> {
            Binding(get: {
                guard let placements = model.form.authSchemeDraft?.placements, placements.indices.contains(index) else { return fallback }
                return placements[index][keyPath: keyPath]
            }, set: { newValue in
                guard let count = model.form.authSchemeDraft?.placements.count, index < count else { return }
                model.form.authSchemeDraft?.placements[index][keyPath: keyPath] = newValue
            })
        }
        let location = binding(\.location, .header)
        return HStack(spacing: Space.row) {
            Picker("", selection: binding(\.purpose, .appKey)) {
                ForEach(placementPurposes, id: \.self) { purpose in
                    Text(purpose.label).tag(purpose)
                }
            }
            .labelsHidden()
            .frame(width: Column.purpose)
            Picker("", selection: location) {
                Text("헤더").tag(AuthScheme.Location.header)
                Text("경로").tag(AuthScheme.Location.path)
                Text("질의").tag(AuthScheme.Location.query)
            }
            .labelsHidden()
            .fixedSize()
            TextField("이름", text: binding(\.name, ""))
            if location.wrappedValue == .header {
                TextField("접두 (예: Bearer )", text: Binding(get: { binding(\.prefix, nil).wrappedValue ?? "" },
                                                            set: { binding(\.prefix, nil).wrappedValue = $0 }))
                    .frame(width: Column.label)
            }
            IconButton("minus.circle", help: "자리 삭제") {
                if let count = model.form.authSchemeDraft?.placements.count, index < count {
                    model.form.authSchemeDraft?.placements.remove(at: index)
                }
            }
        }
    }

    // MARK: 터널

    @ViewBuilder
    private var tunnelEditor: some View {
        SectionTitle("터널")
        LabeledRow("SSH 항목") {
            Picker("", selection: Binding(get: { model.form.tunnel?.viaItemID?.uuidString ?? "" },
                                          set: { text in
                                              let id = UUID(uuidString: text)
                                              if model.form.tunnel == nil { model.form.tunnel = TunnelDraft() }
                                              model.form.tunnel?.viaItemID = id
                                          })) {
                Text("없음").tag("")
                ForEach(model.context.sshItems, id: \.id) { item in
                    Text(item.label).tag(item.id.uuidString)
                }
            }
            .labelsHidden()
        }
        if model.form.tunnel?.viaItemID != nil {
            LabeledRow("원격 호스트") {
                TextField("10.0.0.5", text: Binding(get: { model.form.tunnel?.remoteHost ?? "" },
                                                    set: { model.form.tunnel?.remoteHost = $0 }))
            }
            LabeledRow("포트") {
                TextField("8080", text: Binding(get: { model.form.tunnel?.remotePort ?? "" },
                                                set: { model.form.tunnel?.remotePort = $0 }))
            }
        }
        Text("터널 너머 API 면 SSH 자격 증명 항목으로 터널을 먼저 열고 로컬 주소로 호출합니다")
            .textStyle(.fine)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 메모 · 직접 지정

    /// 호스트 · 접속 방법 같은 부가 정보를 적는 자유 텍스트.
    @ViewBuilder
    private var memoEditor: some View {
        SectionTitle("메모")
        TextEditor(text: $model.form.memo)
            .textStyle(.body)
            .frame(height: Self.memoHeight)
            .overlay(RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                .strokeBorder(Palette.cardBorder, lineWidth: Palette.cardBorderWidth))
        Text("메모는 AI 가 nook list 로 읽습니다. 비밀 값은 적지 않습니다")
            .textStyle(.fine)
    }

    /// 마지막 수단 run 의 허용 명령 · 환경 변수 이름. 맨 뒤에 접어 두고 「직접 지정…」 시트에서 넣는다.
    private var directSummary: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            HStack(spacing: Space.row) {
                Text("직접 지정 (마지막 수단 nook run): \(allowedSummary)")
                    .textStyle(.note)
                Spacer()
                Button("직접 지정…") { editingCommands = true }
                    .buttonKind(.secondary)
                    .help("위 어댑터로 안 되는 경우에만 씁니다. 허용 명령과 필드의 환경 변수 이름을 직접 넣습니다")
            }
            if model.form.allowedCommands.contains(where: \.runsArbitraryCommands) {
                Label("셸 · env 가 들어 있습니다. 허용 목록이 사실상 전부 허용이 됩니다", systemImage: "exclamationmark.triangle")
                    .textStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 적은 명령이 없으면 파일 키 항목은 ssh 가 기본이고(#1479), 그 밖은 거부다(디폴트 디나이).
    private var allowedSummary: String {
        let written = model.form.allowedCommands.filter { !$0.executable.trimmingCharacters(in: .whitespaces).isEmpty }
        if !written.isEmpty { return "허용 명령 \(written.count)개" }
        return model.form.hasFileKey ? "ssh (기본)" : "없음 — nook run 거부"
    }

    /// 「직접 지정…」 시트: 허용 명령 줄과 필드의 환경 변수 이름. 닫아도 저장 버튼을 눌러야 금고에 적용된다.
    private var commandsSheet: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            HStack {
                SectionTitle("허용 명령")
                Spacer()
                Button("명령 추가") { model.form.allowedCommands.append(.init()) }
                    .buttonKind(.secondary)
            }
            ForEach(model.form.allowedCommands.indices, id: \.self) { index in
                commandRow(index)
            }
            Text("절대경로 · 인자 앞부분(비우면 모든 인자) · 출력의 값은 ***로 가립니다")
                .textStyle(.fine)
                .fixedSize(horizontal: false, vertical: true)
            SectionTitle("환경 변수 이름")
            ForEach(model.form.fields.indices, id: \.self) { index in
                environmentRow(index)
            }
            HStack {
                Spacer()
                Button("완료") { editingCommands = false }
                    .buttonKind(.primary)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(Space.screen)
        .frame(width: Self.commandsSheetWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func environmentRow(_ index: Int) -> some View {
        let fieldName = model.form.fields.indices.contains(index) ? model.form.fields[index].name : ""
        let shown = fieldName.isEmpty ? RegisterForm.placeholderName(at: index) : fieldName
        return LabeledRow(shown) {
            TextField(EnvironmentName.defaultName(for: shown) ?? "API_TOKEN",
                      text: Binding(get: { model.form.fields.indices.contains(index) ? model.form.fields[index].environmentName ?? "" : "" },
                                    set: { if model.form.fields.indices.contains(index) { model.form.fields[index].environmentName = $0 } }))
                .textStyle(.codeSmall)
        }
    }

    private func commandRow(_ index: Int) -> some View {
        let commands = model.form.allowedCommands
        let draft = commands.indices.contains(index) ? commands[index] : RegisterForm.CommandDraft()
        let executable = Binding(
            get: { model.form.allowedCommands.indices.contains(index) ? model.form.allowedCommands[index].executable : "" },
            set: { if model.form.allowedCommands.indices.contains(index) { model.form.allowedCommands[index].executable = $0 } })
        let prefix = Binding(
            get: { model.form.allowedCommands.indices.contains(index) ? model.form.allowedCommands[index].argumentPrefix : "" },
            set: { if model.form.allowedCommands.indices.contains(index) { model.form.allowedCommands[index].argumentPrefix = $0 } })
        return VStack(alignment: .leading, spacing: Space.hairline) {
            HStack(spacing: Space.row) {
                TextField(model.form.hasFileKey ? "/usr/bin/ssh" : "/usr/bin/curl", text: executable)
                    .textStyle(.codeSmall)
                TextField("인자 앞부분", text: prefix)
                    .textStyle(.codeSmall)
                    .frame(width: 130)
                IconButton("minus.circle", help: "명령 삭제") {
                    if model.form.allowedCommands.indices.contains(index) { model.form.allowedCommands.remove(at: index) }
                }
            }
            if draft.runsArbitraryCommands {
                Label("셸 · env 는 인자로 받은 아무 명령이나 실행합니다. 넣으면 허용 목록이 사실상 전부 허용이 되고 값을 찍어 낼 수 있습니다",
                      systemImage: "exclamationmark.triangle")
                    .textStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
