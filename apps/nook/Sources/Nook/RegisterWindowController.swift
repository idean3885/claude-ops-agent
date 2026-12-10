import AppKit
import NookCore
import SwiftUI

/// 등록 · 수정 화면의 입력 값. 값은 화면 입력으로만 받는다.
final class RegisterModel: ObservableObject {
    @Published var form = RegisterForm.new
}

/// 등록 · 수정 윈도우. 팝오버와 같은 카드 구성으로 그린다 (#1426, #1466).
/// 회전도 여기서 한다: 키마다 「생성」으로 새 값을 넣고 저장이 확정이다 (#1472).
final class RegisterWindowController: NSWindowController, NSWindowDelegate {
    private let vault: VaultFile
    private let model = RegisterModel()
    /// 「생성」이 쓰는 규칙 (#1458). 생성 버튼 옆 메뉴에서 고른다.
    private let rules: RuleSelection
    /// 저장할 때 고른 파일 키의 원본 경로를 「원본 남음」으로 적는다. 원본을 지울지는 nook run 이 처음 성공한 뒤 묻는다 (#1479).
    private let originals: RemainingOriginals
    /// 지문 확인 (금고 잠금의 confirm, 암호 대체 없음). SSH 위임의 쓰기를 켤 때 쓴다 (#1483).
    private let confirmFingerprint: (String) throws -> Void

    init(vault: VaultFile, rules: RuleSelection, originals: RemainingOriginals,
         confirmFingerprint: @escaping (String) throws -> Void) {
        self.vault = vault
        self.rules = rules
        self.originals = originals
        self.confirmFingerprint = confirmFingerprint
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let view = RegisterView(model: model, rules: rules,
                                generate: { [weak self] index in self?.generate(fieldAt: index) },
                                pickFile: { [weak self] in self?.pickFileKey() },
                                grantWrite: { [weak self] in self?.grantWrite() },
                                save: { [weak self] in self?.save() },
                                sizeChanged: { [weak self] size in self?.requestFit(contentSize: size) })
        let hosting = NSHostingView(rootView: view)
        // 윈도우 크기는 hosting 이 아니라 fit(contentSize:) 이 맞춘다. hosting 에 맡기면 칸을 더할 때 위아래로 함께 커졌다 (#1472).
        hosting.sizingOptions = []
        window.contentView = hosting
        // 창 크기를 내용에 맞춘다. 고정 크기로 두면 여백이 잘리고 칸이 눌렸다 (#1426).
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

    /// 등록 화면을 채워 보인다. 비밀 텍스트 키 값은 언제 열어도 화면에 내지 않는다 (#1426). 비워 두면 저장 값이 남는다 (#1472).
    func present(_ form: RegisterForm) {
        model.form = form
        window?.title = form.title
        // 보이기 전에 레이아웃을 끝내고 크기를 맞춘다. 보인 뒤 맞추면 여는 순간 크기가 바뀌어 보였다 (#1474).
        window?.contentView?.layoutSubtreeIfNeeded()
        applyPendingFit()
        // 크기는 뷰가 알리는 내용 크기로 맞춘다(fit). fittingSize 는 sizingOptions 가 비어 있어 0 이다 (#1472).
        showWindow(nil)
        // 수정 화면은 금고를 지문으로 연 직후 뜬다. 앱을 앞으로 올리지 않으면 지문 뒤 되살아난 다른 앱 뒤에 숨는다 (#1483).
        bringToFront()
    }

    /// 키 줄의 「생성」: 선택한 규칙으로 새 값을 만들어 그 칸과 클립보드에 넣는다. 목적지에서 바꾼 뒤 누르는 저장이 확정이다 (#1422, #1472).
    private func generate(fieldAt index: Int) {
        guard model.form.fields.indices.contains(index) else { return }
        model.form.fillGenerated(SecretClipboard.copyNewPassword(rule: rules.selected), at: index)
    }

    /// SSH 위임 「쓰기」 체크를 켠다 (#1483). 지문을 받아야 켜진다. 켠 시각부터 30분이고 저장하면 금고에 적용된다.
    /// 체크를 누른 갱신이 끝난 뒤 묻는다. 지문 대화상자를 기다리는 동안 메인 큐가 멈추는 것은 팝오버의 「지문으로 열기」와 같다.
    private func grantWrite() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let name = self.model.form.name.trimmingCharacters(in: .whitespaces)
            do {
                try self.confirmFingerprint("SSH 쓰기 위임 켜기(30분): \(name.isEmpty ? "새 항목" : name)")
                self.model.form.grantWrite(at: Date())
                AppLog.result("ssh-write-grant", host: nil, code: "ok")
            } catch {
                AppLog.result("ssh-write-grant", host: nil, code: LogCode(error: error))
            }
            self.bringToFront()
        }
    }

    /// 지문 대화상자가 닫히면 시스템이 앞에 있던 다른 앱을 되살려 이 윈도우가 그 뒤로 숨는다. 지문 뒤에는 다시 앞으로 올린다 (#1483).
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
        panel.message = "PEM 같은 키 파일을 고른다. 내용이 금고에 암호화돼 저장되고 백업 사본에도 들어간다"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.addFileKey(from: url)
        }
    }

    private func addFileKey(from url: URL) {
        let limitText = ByteCountFormatter.string(fromByteCount: Int64(RegisterForm.fileKeyLimit), countStyle: .file)
        // 큰 파일을 통째로 읽기 전에 크기부터 본다.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > RegisterForm.fileKeyLimit {
            warn("파일 키로 담을 수 없습니다.", detail: "파일이 \(limitText) 보다 큽니다. 키 파일(PEM 등)만 담는다.")
            return
        }
        do {
            let contents = try Data(contentsOf: url)
            try model.form.addFileKey(contents: contents, fileName: url.lastPathComponent, source: url)
            AppLog.result("file-key-add", host: nil, code: "ok")
        } catch RegisterForm.FileKeyRejection.tooLarge {
            warn("파일 키로 담을 수 없습니다.", detail: "파일이 \(limitText) 보다 큽니다. 키 파일(PEM 등)만 담는다.")
        } catch {
            AppLog.result("file-key-add", host: nil, code: LogCode(error: error))
            warn("파일을 읽지 못했습니다.", detail: LogCode(error: error).text)
        }
    }

    /// 저장하면 그 항목의 보류 중 넣은 것이 지워진다(VaultContents.save).
    /// 저장 직후에는 원본을 지울지 묻지 않는다. 고른 파일의 원본 경로를 「원본 남음」으로 적고, 그 키로 nook run 이 처음 성공하면 묻는다 (#1479).
    @discardableResult
    private func save() -> Bool {
        let item: VaultItem
        do {
            item = try model.form.build()
        } catch {
            warn("항목을 저장할 수 없습니다.", detail: Self.reason(error))
            return false
        }
        let host = item.destination.webHost
        do {
            try vault.update { try $0.save(item) }
            AppLog.result("save", host: host, code: "ok")
        } catch {
            let code = LogCode(error: error)
            AppLog.result("save", host: host, code: code)
            bringToFront()
            warn("저장하지 못했습니다.", detail: code.text)
            return false
        }
        // 「원본 남음」은 금고에서 다시 읽은 항목에 같은 바이트가 있는 파일 키만 적는다. 금고에 없는 키의 원본을 지우자고 하면 키를 잃는다.
        if let stored = (try? vault.load())?.item(id: item.id) {
            do {
                try originals.replace(itemID: stored.id, with: model.form.remainingOriginals(stored: stored))
            } catch {
                AppLog.result("file-key-original-remember", host: nil, code: LogCode(error: error))
            }
        }
        model.form = .new
        window?.close()
        return true
    }

    /// 생성한 값을 저장하지 않고 닫으려 하면 묻는다. 목적지에서 이미 그 값으로 바꿨다면 닫는 순간 잃는다 (#1472).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.form.hasUnsavedGeneratedValue else { return true }
        let alert = NSAlert()
        alert.messageText = "생성한 새 값이 저장되지 않았습니다."
        alert.informativeText = "목적지에서 이미 이 값으로 바꿨다면 버리면 잃는다."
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

    private static func reason(_ error: Error) -> String {
        switch error {
        case let rejection as VaultItem.Rejection:
            switch rejection {
            case .emptyName: return "이름을 넣어 주세요."
            case .noFields: return "키를 하나 이상 넣어 주세요."
            case .emptyFieldName: return "키 이름을 넣어 주세요."
            case .duplicateFieldName: return "키 이름이 겹칩니다. 입력 순서가 키를 이름으로 가리킵니다."
            case .unknownFieldInOrder: return "입력 순서에 없는 키가 있습니다."
            case .fileFieldInOrder: return "입력 순서에 파일 키가 있습니다. 파일 키는 타이핑하지 않습니다."
            case .invalidEnvironmentName: return "환경 변수 이름은 영문 대문자 · 숫자 · 밑줄이고 숫자로 시작하지 않습니다 (예: API_TOKEN)."
            case .duplicateEnvironmentName: return "두 키의 환경 변수 이름이 같습니다. 한 값이 다른 값을 덮습니다."
            case .missingEnvironmentName: return "허용 명령이 있으면 모든 키에 환경 변수 이름이 있어야 합니다. 키 이름을 영문으로 바꿔 주세요(아이디 · 암호 · 비밀번호는 USERNAME · PASSWORD 가 됩니다)."
            case .relativeCommandPath: return "허용 명령의 실행 파일은 /usr/bin/curl 처럼 절대 경로로 넣습니다."
            }
        default:
            return "알 수 없는 오류"
        }
    }
}

/// 등록 · 수정 화면 (#1472, #1479, #1483). 이름, 키, SSH 위임(파일 키가 있을 때), 메모, AI 허용 명령 카드다.
/// 허용 명령은 한 줄 요약만 보이고, 직접 적는 입력은 「직접 지정…」 시트에서 한다. 팝오버와 같은 토큰 · 카드(GlassCard)를 쓴다.
/// 환경 · 목적지 · 입력 순서 · 환경 변수 이름은 이 화면에서 정하지 않는다. 수정이면 저장돼 있던 것을 그대로 저장한다(RegisterForm).
private struct RegisterView: View {
    @ObservedObject var model: RegisterModel
    @ObservedObject var rules: RuleSelection
    let generate: (Int) -> Void
    let pickFile: () -> Void
    /// 쓰기 체크를 켜려 할 때. 지문을 받은 뒤 폼에 켠다.
    let grantWrite: () -> Void
    let save: () -> Void
    /// 내용 크기(여백 포함)를 윈도우에 알린다. 윈도우는 위쪽 끝을 고정해 맞춘다 (#1472).
    let sizeChanged: (CGSize) -> Void
    static let width: CGFloat = 440
    /// 메모 칸 높이. 네댓 줄이 보인다.
    static let memoHeight: CGFloat = 72
    /// 허용 명령 직접 지정 시트의 폭.
    static let commandsSheetWidth: CGFloat = 420
    @State private var editingCommands = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            GlassCard {
                SectionTitle(model.form.editingID == nil ? "새 항목" : "등록된 항목을 바꾼다. 비워 둔 비밀 키는 저장된 값 그대로다")
                LabeledField("이름") { TextField("관리 콘솔", text: $model.form.name) }
            }
            GlassCard {
                keysEditor
            }
            if model.form.hasFileKey {
                GlassCard {
                    sshDelegationEditor
                }
            }
            GlassCard {
                memoEditor
            }
            GlassCard {
                allowedCommandsSummary
            }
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

    /// 「키 이름 · 값」 줄 N개와 키 추가 · 파일 키 추가.
    @ViewBuilder
    private var keysEditor: some View {
        SectionTitle("키")
        ForEach(model.form.fields.indices, id: \.self) { index in
            keyRow(index)
        }
        HStack(spacing: Space.row) {
            Button("키 추가") { model.form.addKey() }
                .buttonKind(.secondary)
            Button("파일 키 추가…", action: pickFile)
                .buttonKind(.secondary)
                .help("PEM 같은 로컬 파일을 골라 그 내용을 키로 담는다. nook run 이 실행 동안만 임시 파일로 꺼낸다")
            Spacer()
        }
        if let notice = rules.notice {
            Label(notice, systemImage: "exclamationmark.triangle")
                .textStyle(.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 키 한 줄: 키 이름 · 값(텍스트 키는 입력칸과 생성, 파일 키는 파일 이름) · 삭제. 보류가 있는 키는 아래에 「넣기」.
    private func keyRow(_ index: Int) -> some View {
        // 줄을 지운 직후 SwiftUI 가 지운 자리의 바인딩을 한 번 더 읽을 수 있어, 범위를 벗어나면 빈 값으로 둔다.
        let fields = model.form.fields
        let field = fields.indices.contains(index) ? fields[index] : VaultItem.Field(name: "", value: "", isSecret: false)
        let name = Binding(get: { model.form.fields.indices.contains(index) ? model.form.fields[index].name : "" },
                           set: { model.form.renameField(at: index, to: $0) })
        let value = Binding(get: { model.form.fields.indices.contains(index) ? model.form.fields[index].value : "" },
                            set: { if model.form.fields.indices.contains(index) { model.form.fields[index].value = $0 } })
        return VStack(alignment: .leading, spacing: Space.tight) {
            HStack(spacing: Space.row) {
                TextField(RegisterForm.placeholderName(at: index), text: name)
                    .frame(width: Column.label)
                if field.isFile {
                    fileLabel(index, field)
                    Spacer()
                } else {
                    if field.isSecret {
                        SecureField(model.form.keepsStoredValue(at: index) ? "저장됨 — 바꾸려면 입력" : "", text: value)
                    } else {
                        TextField("", text: value)
                    }
                    IconButton("wand.and.stars", help: "새 값 생성(\(rules.selected.name) 규칙): 이 칸과 클립보드에 넣는다(60초 뒤 지움). 목적지에서 바꾼 뒤 저장") {
                        generate(index)
                    }
                    ruleMenu
                }
                IconButton("minus.circle", help: "키 삭제 (입력 순서에서도 뺀다)") { model.form.removeField(at: index) }
            }
            if model.form.pendingFieldIndex == index {
                pendingRow
            }
        }
    }

    /// 파일 키는 값을 보이지 않는다. 이번에 고른 것은 파일 이름 · 크기, 수정으로 연 것은 「저장됨」이다.
    /// 원본이 아직 이 맥에 남아 있으면 옆에 작게 「원본 남음」을 보인다 (#1479).
    private func fileLabel(_ index: Int, _ field: VaultItem.Field) -> some View {
        let fileName = field.fileName ?? "파일"
        let size = ByteCountFormatter.string(fromByteCount: Int64(field.fileContents?.count ?? 0), countStyle: .file)
        let text = model.form.isNewlyPicked(at: index) ? "\(fileName) (\(size))" : "저장됨 (\(fileName))"
        return HStack(spacing: Space.row) {
            Label(text, systemImage: "doc")
                .textStyle(.note)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("파일 키는 타이핑 · 복사하지 않고 nook run 이 실행 동안만 임시 파일로 꺼낸다. 다시 고르지 않으면 그대로 둔다")
            if model.form.originalRemains(at: index) {
                Text("원본 남음")
                    .textStyle(.fine)
                    .fixedSize()
                    .help("원본 파일이 아직 이 맥에 있다. 이 키로 nook run 이 처음 성공하면 원본을 지울지 묻는다")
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
                Text("보류 값을 넣음 · 저장하면 보류를 지운다")
                    .textStyle(.note)
            } else {
                Text("보류 값 있음")
                    .textStyle(.badge)
                Button("넣기") { model.form.insertPending() }
                    .buttonKind(.secondary)
                    .help("이전 회전에서 만든 새 값을 이 칸에 넣는다. 목적지에서 그 값으로 바꿨다면 넣고 저장")
            }
        }
        .padding(.leading, Column.label + Space.row)
    }

    /// 호스트 · 접속 방법 같은 부가 정보를 적는 자유 텍스트.
    @ViewBuilder
    private var memoEditor: some View {
        SectionTitle("메모")
        TextEditor(text: $model.form.memo)
            .textStyle(.body)
            .frame(height: Self.memoHeight)
            .overlay(RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                .strokeBorder(Palette.cardBorder, lineWidth: Palette.cardBorderWidth))
        Text("메모는 AI 가 nook list 로 읽는다. 비밀 값은 적지 않는다")
            .textStyle(.fine)
    }

    /// 파일 키(PEM)로 서버에 접속하는 AI 에게 맡길 것 (#1483). 조회는 기본으로 맡기고, 쓰기는 긴급할 때 사람이 지문으로 켠다.
    /// 남은 시간은 같은 줄에 보여 카드 높이가 바뀌지 않는다.
    @ViewBuilder
    private var sshDelegationEditor: some View {
        SectionTitle("SSH 위임")
        Toggle("조회 · 터널링", isOn: Binding(get: { model.form.sshDelegation.read },
                                          set: { model.form.setReadDelegated($0) }))
            .toggleStyle(.checkbox)
            .help("AI 가 이 키로 서버를 조회하고 터널을 연다(nook run). 원격에서 무엇을 실행하는지는 Nook 이 막지 못해 선언이다")
        // 주기는 다시 그리기만 맡는다. 남은 분은 지금 시각으로 잰다(직전 주기 시각으로 재면 켠 직후 31분으로 보인다).
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let minutesLeft = model.form.sshDelegation.writeMinutesLeft(at: Date())
            HStack(spacing: Space.row) {
                Toggle("쓰기 (긴급, 30분)", isOn: Binding(get: { minutesLeft != nil },
                                                    set: { $0 ? grantWrite() : model.form.revokeWrite() }))
                    .toggleStyle(.checkbox)
                    .help("켜는 순간 지문을 받는다. 30분 뒤 저절로 꺼지고, 켜진 동안에도 AI 의 쓰기 실행(nook run --write)마다 지문을 받는다")
                if let minutesLeft {
                    Text("남은 \(minutesLeft)분")
                        .textStyle(.badge)
                }
            }
        }
        Text("조회는 AI 가 디버깅에 쓴다. 쓰기는 켤 때 지문을 받는다. 저장하면 적용된다")
            .textStyle(.fine)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// AI 허용 명령의 한 줄 요약과 「직접 지정…」 (#1483). 직접 적는 입력은 고급이라 시트로 옮겼다.
    private var allowedCommandsSummary: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            HStack(spacing: Space.row) {
                Text("AI 허용: \(allowedSummary)")
                    .textStyle(.note)
                Spacer()
                Button("직접 지정…") { editingCommands = true }
                    .buttonKind(.secondary)
                    .help("AI 가 이 항목으로 실행할 수 있는 명령을 직접 적는다. 적으면 기본을 대신한다")
            }
            if model.form.allowedCommands.contains(where: \.runsArbitraryCommands) {
                Label("셸 · env 가 들어 있다. 허용 목록이 사실상 전부 허용이 된다", systemImage: "exclamationmark.triangle")
                    .textStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 적은 명령이 없으면 파일 키 항목은 ssh 가 기본이고(#1479), 그 밖은 거부다(디폴트 디나이).
    private var allowedSummary: String {
        let written = model.form.allowedCommands.filter { !$0.executable.trimmingCharacters(in: .whitespaces).isEmpty }
        if !written.isEmpty { return "명령 \(written.count)개" }
        return model.form.hasFileKey ? "ssh (기본)" : "없음 — nook run 거부"
    }

    /// 「직접 지정…」 시트: 허용 명령 줄을 더하고 고친다. 닫아도 저장 버튼을 눌러야 금고에 적용된다.
    private var commandsSheet: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            HStack {
                SectionTitle("AI 허용 명령")
                Spacer()
                Button("명령 추가") { model.form.allowedCommands.append(.init()) }
                    .buttonKind(.secondary)
            }
            ForEach(model.form.allowedCommands.indices, id: \.self) { index in
                commandRow(index)
            }
            Text("절대경로 · 인자 앞부분(비우면 모든 인자) · 출력의 값은 ***로 가림")
                .textStyle(.fine)
                .fixedSize(horizontal: false, vertical: true)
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
                Label("셸 · env 는 인자로 받은 아무 명령이나 실행한다. 넣으면 허용 목록이 사실상 전부 허용이 되고 값을 찍어 낼 수 있다",
                      systemImage: "exclamationmark.triangle")
                    .textStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
