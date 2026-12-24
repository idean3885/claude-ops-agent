import AppKit
import Combine
import NookCore
import NookModules
import NookUI
import SwiftUI

/// 사람이 확인(값 삭제 확인 · Touch ID)을 거절했다. 금고 쓰기(VaultFile.update) 안에서 던져 아무것도 쓰지 않는다.
struct NotConfirmed: Error {}

/// 값이 함께 지워질 때의 확인 (docs/design/secrets.md 「흐름」 값 참조, #1507). 문구는 「항목 › 필드」만 담는다(ValueRemovalNotice).
/// 금고 쓰기 안에서 묻고, 거절이면 부르는 쪽이 NotConfirmed 를 던진다.
enum ValueRemovalConfirm {
    static func ask(_ detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "값도 함께 지울까요?"
        alert.informativeText = detail + "\n\n취소하면 아무것도 바꾸지 않습니다."
        alert.addButton(withTitle: "지우기")
        alert.addButton(withTitle: "취소")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// 참조 추가 화면 상태. 항목 이름 · 필드 이름 · 용도만 담고 값 내용은 없다.
final class ReferenceModel: ObservableObject {
    struct ItemChoice: Identifiable, Equatable {
        let id: UUID
        let label: String
    }

    @Published var board = ReferenceBoard(itemID: UUID())
    @Published var items: [ItemChoice] = []
    /// 항목마다 필드 열의 줄.
    @Published var fields: [UUID: [ReferenceFieldChoice]] = [:]
    /// 필드가 생길 항목(이름이 겹칠 때 번호를 붙이려고 필드 이름을 본다).
    var target: VaultItem?

    func label(of itemID: UUID?) -> String {
        items.first { $0.id == itemID }?.label ?? ""
    }
}

/// 참조 추가 윈도우 (docs/design/secrets.md 「흐름」 값 참조, #1507). 항목 목록 열 → 그 항목의 필드 열이 사람이 고를 때마다 오른쪽에 펼쳐진다
/// (Miller columns). 화면을 넘기지 않고 옆으로 늘어나, 지나온 선택이 왼쪽에 그대로 보인다.
/// 필드를 체크할 때마다 붙는 곳 열에 줄이 쌓이고, 「저장」은 Touch ID 를 한 번 받은 뒤 쌓인 줄을 모두 더한다 (#1512). 윈도우를 닫으면 아무것도 저장하지 않는다.
final class ReferenceWindowController: NSWindowController, NSWindowDelegate {
    private let vault: VaultFile
    private let model = ReferenceModel()
    private let toast = ToastState()
    private var sizing: WindowSizing?
    private let confirmTouchID: (String) throws -> Void
    private var columnWatch: AnyCancellable?
    /// 저장한 뒤 부른다(그 항목 id). 앱은 목록을 새로 읽고 조회 화면을 연다.
    var onSaved: ((UUID) -> Void)?
    /// 저장하지 않고 닫으면 부른다(그 항목 id). 하위 진입은 연 자리(조회 화면)로 돌아간다 (#1507 유저 플로우 3).
    var onCancelled: ((UUID) -> Void)?
    /// 이 열 보기를 연 조회 화면의 항목. 저장하면 비운다.
    private var returnItemID: UUID?

    init(vault: VaultFile, confirmTouchID: @escaping (String) throws -> Void) {
        self.vault = vault
        self.confirmTouchID = confirmTouchID
        let window = GlassWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let view = ReferenceView(model: model,
                                 toggle: { [weak self] in self?.toggle($0) },
                                 cancel: { [weak self] in self?.window?.close() },
                                 save: { [weak self] in self?.save() })
        window.setGlassContent(view.toast(toast))
        sizing = WindowSizing(window, key: "referenceWindowSize", width: Column.reference * 2, minimum: CGSize(width: 580, height: 320))
        window.delegate = self
        // 열이 펼쳐질 때마다 윈도우 폭을 맞춘다. 왼쪽 위 모서리는 그대로 둬 지나온 열이 움직이지 않는다.
        columnWatch = model.$board.map(\.columns).removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.fitToColumns() }
        }
    }

    required init?(coder: NSCoder) { nil }

    /// 그 항목에서 연다. 금고는 열려 있어야 한다(AppDelegate 가 Touch ID 로 연 뒤 부른다).
    func present(itemID: UUID, contents: VaultContents) {
        let target = contents.item(id: itemID)
        model.target = target
        returnItemID = itemID
        let sources = contents.referenceSources(for: itemID)
        model.items = sources.map { ReferenceModel.ItemChoice(id: $0.id, label: ItemLabel.text($0)) }
        model.fields = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, contents.referenceFields(of: $0.id, for: itemID)) })
        model.board = ReferenceBoard(itemID: itemID)
        toast.show(nil)
        window?.title = "참조 추가: \(target.map(ItemLabel.text) ?? "")"
        fitToColumns()
        if window?.isVisible != true { window?.center() }
        window?.moveToFocusedScreen()
        bringToFront()
    }

    private func fitToColumns() {
        // 붙는 곳 열까지 센다. 조절하지 않았으면 열이 펼쳐질 때마다 폭이 늘고, 조절했으면 그 폭을 나눠 쓴다.
        let count = CGFloat(model.board.columns.count + 1)
        sizing?.natural(CGSize(width: Space.screen * 2 + count * Column.reference + (count - 1) * Space.section, height: Column.referenceHeight))
        sizing?.prepare()
    }

    /// Touch ID 대화상자가 닫히면 다른 앱이 앞으로 올 수 있어 다시 올린다.
    /// 보이는 참조 추가 윈도우의 항목. 닫혀 있으면 nil (#1507 겹치는 저장 막기).
    var openItemID: UUID? { window?.isVisible == true ? model.board.itemID : nil }

    /// 담아 둔 줄이 있으면 묻는다. Esc 도 이 길로 닫는다 (#1571).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !model.board.rows.isEmpty else { return true }
        NSAlert.confirmDiscard(on: sender, detail: "담아 둔 참조 \(model.board.rows.count)개를 더하지 않고 닫습니다.",
                               save: { [weak self] in self?.save() }, discard: { [weak self] in self?.window?.close() })
        return false
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize { sizing?.allowed(frameSize) ?? frameSize }

    /// 저장 없이 닫혔으면(취소 · 닫기 버튼) 연 조회 화면으로 돌아간다.
    func windowWillClose(_ notification: Notification) {
        guard let id = returnItemID else { return }
        returnItemID = nil
        onCancelled?(id)
    }

    /// 이미 열린 참조 추가 윈도우를 앞으로 가져온다.
    func focus() { bringToFront() }

    private func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 필드 열의 체크를 바꾼다. 이 항목에 이미 있는 값이면 막지 않고 토스트로 알린다(줄은 늘지 않는다).
    private func toggle(_ field: ReferenceFieldChoice) {
        guard let duplicate = model.board.toggleField(field, in: model.target), let target = model.target else { return }
        toast.show(ExistingValueNotice.duplicate(ValuePath.of(target, field: duplicate)))
    }

    /// 「저장」: Touch ID 한 번 → 이 항목에 쌓인 줄마다 같은 값을 가리키는 필드를 더한다. 하나라도 저장할 수 없으면 모두 저장하지 않는다.
    /// 필드를 더할 뿐이라 지워지는 값은 없다.
    private func save() {
        let additions = model.board.additions()
        guard !additions.isEmpty else { return }
        let sources = additions.map { addition in
            "\(model.label(of: addition.sourceItemID)) › \(addition.sourceFieldName)"
        }
        let target = model.target.map(ItemLabel.text) ?? ""
        do {
            try confirmTouchID("참조 추가: \(ValuePath.summary(sources)) → \(target)")
        } catch {
            // Touch ID 를 취소하면 저장하지 않고 닫는다. 닫히면 연 조회 화면으로 돌아간다 (docs/design/secrets.md 유저 플로우 3).
            AppLog.result("reference-add", host: nil, code: "not-confirmed")
            window?.close()
            return
        }
        bringToFront()
        do {
            try vault.update { try $0.addReferences(additions) }
            AppLog.result("reference-add", host: nil, code: "ok")
        } catch {
            AppLog.result("reference-add", host: nil, code: LogCode(error: error))
            warn("저장하지 못했습니다.", detail: Self.reason(error))
            return
        }
        returnItemID = nil
        window?.close()
        onSaved?(model.board.itemID)
    }

    private func warn(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    private static func reason(_ error: Error) -> String {
        switch error {
        case VaultContents.ReferenceRejection.unknownItem: return "이 항목이 없습니다."
        case VaultContents.ReferenceRejection.unknownSource: return "고른 항목이 없습니다."
        case VaultContents.ReferenceRejection.unknownField: return "고른 필드가 그 항목에 없습니다."
        case VaultContents.ReferenceRejection.alreadyReferenced: return "이 항목에 그 값을 가리키는 필드가 이미 있습니다."
        case VaultItem.Rejection.emptyFieldName: return "필드 이름을 넣어 주세요."
        case VaultItem.Rejection.duplicateFieldName: return "같은 이름의 필드가 이미 있습니다. 필드 이름을 바꿔 주세요."
        case VaultItem.Rejection.purposeKindMismatch: return "파일 키는 파일 키 용도로만 가리킵니다."
        case let rejection as AuthScheme.Rejection where rejection == .ambiguousPurpose || rejection == .unknownPurpose:
            return "인증 방식이 가리키는 용도의 필드가 하나가 아니게 됩니다. 용도를 바꿔 주세요."
        default: return LogCode(error: error).text
        }
    }
}

private struct ReferenceView: View {
    @ObservedObject var model: ReferenceModel
    let toggle: (ReferenceFieldChoice) -> Void
    let cancel: () -> Void
    let save: () -> Void

    /// 붙는 곳(지금 항목)의 이름. 안내 줄과 붙는 곳 열 제목에 쓴다.
    private var targetLabel: String { model.target.map(ItemLabel.text) ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            // 무엇을 하는 화면인지: 가져오는 쪽 → 붙는 쪽 (#1507). 붙는 곳이 제목에만 있으면 결과를 예상할 수 없었다.
            Text("「\(targetLabel)」에 다른 항목의 필드를 가져옵니다. 가져올 항목 → 필드를 체크하면 오른쪽 붙는 곳에 쌓입니다")
                .textStyle(.note)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: Space.section) {
                ForEach(model.board.columns, id: \.self) { column in
                    GlassCard { columnView(column) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                GlassCard { targetColumn }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .textFieldStyle(.roundedBorder)
        .padding(Space.screen)
    }

    @ViewBuilder
    private func columnView(_ column: ReferenceBoard.Column) -> some View {
        switch column {
        case .items: itemsColumn
        case .fields: fieldsColumn
        }
    }

    // MARK: 항목 목록 열

    @ViewBuilder
    private var itemsColumn: some View {
        SectionTitle("가져올 항목")
        if model.items.isEmpty {
            Text("참조할 다른 항목이 없습니다")
                .textStyle(.note)
        }
        ScrollArea {
            VStack(alignment: .leading, spacing: Space.tight) {
                ForEach(model.items) { item in
                    selectableRow(selected: model.board.sourceItemID == item.id, help: item.label,
                                  action: { model.board.selectItem(item.id) }) {
                        Text(item.label)
                            .textStyle(.emphasis)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if model.board.sourceItemID == item.id { Image(systemName: "chevron.right") }
                    }
                }
            }
        }
        Text("항목을 고르면 옆에 그 항목의 필드가 펼쳐집니다")
            .textStyle(.fine)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("취소", action: cancel)
                .buttonKind(.secondary)
                .help("저장하지 않고 닫습니다")
            Spacer()
        }
    }

    // MARK: 필드 열

    @ViewBuilder
    private var fieldsColumn: some View {
        let sourceID = model.board.sourceItemID
        SectionTitle("가져올 필드 · " + model.label(of: sourceID))
        ScrollArea {
            VStack(alignment: .leading, spacing: Space.tight) {
                ForEach(sourceID.flatMap { model.fields[$0] } ?? []) { field in
                    fieldRow(field)
                }
            }
        }
        Text("여러 개를 체크할 수 있고, 다른 항목으로 옮겨도 담은 줄은 남습니다")
            .textStyle(.fine)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 붙는 곳 열 (지금 항목, 고정)

    @ViewBuilder
    private var targetColumn: some View {
        SectionTitle("붙는 곳 · " + targetLabel)
        ScrollArea {
            VStack(alignment: .leading, spacing: Space.tight) {
                ForEach(model.target?.fields ?? [], id: \.name) { field in
                    HStack(spacing: Space.row) {
                        Text(field.name)
                            .textStyle(.emphasis)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(field.purpose.label)
                            .textStyle(.note)
                        Spacer()
                    }
                    .padding(Space.tight)
                }
                // 새로 붙을 줄. 저장하기 전에 결과를 보이고 그 자리에서 고친다.
                ForEach(model.board.rows) { row in
                    addedRow(row)
                }
            }
        }
        if !model.board.rows.isEmpty {
            Text("같은 값을 가리키는 필드가 생깁니다. 어느 항목에서 값을 바꿔도 가리키는 모든 필드에 반영됩니다")
                .textStyle(.fine)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button("저장", action: save)
                .buttonKind(.primary)
                .disabled(model.board.additions().isEmpty)
                .help("Touch ID 를 한 번 받은 뒤 쌓인 줄을 모두 이 항목에 더합니다")
        }
    }

    /// 필드 한 줄: 체크 · 이름 · 용도. 이 항목이 이미 가리키는 값도 누를 수 있고, 누르면 토스트로 알린다.
    private func fieldRow(_ field: ReferenceFieldChoice) -> some View {
        let checked = model.board.isChecked(field)
        return selectableRow(selected: checked, help: field.name, action: { toggle(field) }) {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
            Text(field.name)
                .textStyle(.emphasis)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(field.purpose.label)
                .textStyle(.note)
            Spacer()
            if field.existingFieldName != nil {
                Text("이미 참조함")
                    .textStyle(.fine)
            }
        }
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    /// 쌓인 한 줄: 필드 이름 · 빼기, 아래에 가져온 곳 · 용도.
    private func addedRow(_ row: ReferenceRow) -> some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            HStack(spacing: Space.row) {
                Image(systemName: "plus")
                TextField(row.source.name, text: Binding(get: { row.fieldName }, set: { model.board.setFieldName($0, of: row.id) }))
                IconButton(.remove, help: "이 줄을 뺍니다") { model.board.removeRow(row.id) }
            }
            HStack(spacing: Space.row) {
                Text("← \(model.label(of: row.sourceItemID)) › \(row.source.name)")
                    .textStyle(.note)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                purposePicker(row)
            }
        }
        .padding(Space.tight)
        .background(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous)
            .fill(Palette.selectedFill))
    }

    /// 새 필드의 용도. 파일 키는 파일 키로만 가리킨다.
    @ViewBuilder
    private func purposePicker(_ row: ReferenceRow) -> some View {
        if row.source.isFile {
            Text(Purpose.fileKey.label)
                .textStyle(.note)
        } else {
            Picker("", selection: Binding(get: { row.purpose }, set: { model.board.setPurpose($0, of: row.id) })) {
                ForEach(RegisterForm.textPurposes, id: \.self) { purpose in
                    Text(purpose.label).tag(purpose)
                }
            }
            .labelsHidden()
            .frame(width: Column.purpose)
            .help("용도: 인증 방식과 어댑터가 이 값을 대상의 어디에 넣을지 정합니다")
        }
    }

    /// 열 안의 누를 수 있는 한 줄.
    private func selectableRow<Label: View>(selected: Bool, help: String, action: @escaping () -> Void,
                                            @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            HStack(spacing: Space.row) { label() }
                .padding(Space.tight)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous)
                    .fill(selected ? Palette.selectedFill : Color.clear))
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .help(help)
    }
}
