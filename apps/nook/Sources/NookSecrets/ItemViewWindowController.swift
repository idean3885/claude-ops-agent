import AppKit
import NookCore
import NookUI
import SwiftUI

/// 조회 화면의 상태. 값은 없다(ItemOverview 는 값을 담지 않는다).
final class ItemViewModel: ObservableObject {
    @Published var itemID: UUID?
    @Published var overview: ItemOverview?
}

/// 항목을 열면 먼저 뜨는 조회 화면 (#1485). 필드 이름 · 용도 · 값은 가림 · 참조 · 어댑터 · 위임 · 인증 방식 유무 · 터널.
/// 「수정」은 편집 화면을 연다. 금고가 잠긴 뒤라면 그때 Touch ID 를 받는다(AppDelegate 가 EditorOpening 으로 정한다).
/// 「참조 추가」는 이 항목에서 참조 추가 열 보기를 연다. 다른 항목 필드의 값을 가리키는 필드를 이 항목에 더한다 (#1507).
/// 텍스트 필드 줄의 「복사」는 항목 id 와 필드 이름만 넘긴다. 값은 AppDelegate 가 금고에서 읽어 클립보드 입구로 넘긴다 (#1507).
final class ItemViewWindowController: NSWindowController {
    private let model = ItemViewModel()
    private let toast = ToastState()

    init(edit: @escaping (UUID) -> Void, addReference: @escaping (UUID) -> Void, copy: @escaping (UUID, String) -> Void) {
        let window = GlassWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let view = ItemView(model: model, edit: { [weak self] in
            guard let id = self?.model.itemID else { return }
            edit(id)
        }, addReference: { [weak self] in
            guard let id = self?.model.itemID else { return }
            addReference(id)
        }, copy: { [weak self] fieldName in
            guard let id = self?.model.itemID else { return }
            copy(id, fieldName)
        }, close: { [weak self] in self?.dismiss() })
        window.setGlassContent(view.toast(toast))
    }

    required init?(coder: NSCoder) { nil }

    /// notice 는 편집 저장이 이미 있는 값을 가리켰을 때의 토스트 문구다 (#1512).
    func present(_ item: VaultItem, in contents: VaultContents, notice: String? = nil) {
        model.itemID = item.id
        model.overview = ItemOverview.make(item, in: contents, at: Date())
        window?.title = model.overview?.title ?? "항목"
        if let hosting = window?.contentView {
            hosting.layoutSubtreeIfNeeded()
            window?.setContentSize(hosting.fittingSize)
        }
        NSApp.activate(ignoringOtherApps: true)
        if window?.isVisible != true { window?.center() }
        window?.moveToFocusedScreen()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        toast.show(notice)
    }

    /// 열린 조회 화면에 토스트를 띄운다.
    func notify(_ notice: String?) { toast.show(notice) }

    /// 편집 화면을 열면 조회 화면은 닫는다. 저장 뒤에는 다시 연다.
    func dismiss() {
        window?.close()
    }
}

private struct ItemView: View {
    @ObservedObject var model: ItemViewModel
    let edit: () -> Void
    let addReference: () -> Void
    let copy: (String) -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            if let overview = model.overview {
                GlassCard {
                    SectionTitle(overview.title)
                    LabeledRow("태그", alignment: overview.tags.isEmpty ? .center : .top) {
                        if overview.tags.isEmpty {
                            Text("없음").textStyle(.note)
                        } else {
                            WrapLayout { ForEach(overview.tags) { TagChip($0.name) } }
                        }
                    }
                    LabeledRow("종류") { Text(overview.kind).textStyle(.note) }
                    LabeledRow("어댑터") { Text(overview.adapter).textStyle(.note) }
                    if let passwordsApp = overview.passwordsApp {
                        LabeledRow("암호 앱") { Text(passwordsApp).textStyle(.note) }
                    }
                    if let deletion = overview.deletion {
                        Text(deletion)
                            .textStyle(.warning)
                    }
                }
                GlassCard {
                    SectionTitle("필드")
                    ForEach(Array(overview.fields.enumerated()), id: \.offset) { _, field in
                        HStack(spacing: Space.row) {
                            Text(field.name)
                                .textStyle(.emphasis)
                                .frame(width: Column.label, alignment: .leading)
                                .lineLimit(1)
                            Text(field.purpose)
                                .textStyle(.note)
                                .frame(width: Column.purpose, alignment: .leading)
                            Text(field.value ?? ItemOverview.hiddenValue)
                                .textStyle(.note)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            Spacer()
                            if let reference = field.reference {
                                Text(reference)
                                    .textStyle(.badge)
                            }
                            if field.canCopy {
                                Button("복사") { copy(field.name) }
                                    .buttonKind(.secondary)
                                    .help("클립보드에 복사합니다. 클립보드 기록 앱이 저장하지 않게 숨김 표시를 달고 60초 뒤 지웁니다")
                            }
                        }
                    }
                }
                GlassCard {
                    SectionTitle("AI 위임")
                    if overview.delegations.isEmpty {
                        Text("위임할 어댑터가 없습니다 (SSH · API 자격 증명 · 등록한 프로그램 항목만)")
                            .textStyle(.note)
                    }
                    ForEach(overview.delegations, id: \.self) { line in
                        Text(line)
                            .textStyle(.note)
                    }
                    Text(overview.authScheme)
                        .textStyle(.note)
                    if let tunnel = overview.tunnel {
                        LabeledRow("터널") { Text(tunnel).textStyle(.note) }
                    }
                }
                HStack {
                    Spacer()
                    MoreMenu(help: "참조 추가: 다른 항목의 필드를 골라, 같은 값을 가리키는 필드를 이 항목에 더합니다") {
                        MenuItem("참조 추가", action: addReference)
                    }
                    .disabled(overview.deletion != nil)
                    Button("수정", action: edit)
                        .buttonKind(.primary)
                        .disabled(overview.deletion != nil)
                        .help("편집 화면을 엽니다. 금고가 잠겨 있으면 Touch ID 를 받습니다")
                    Button("닫기", action: close)
                        .buttonKind(.secondary)
                }
            }
        }
        .padding(Space.screen)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
