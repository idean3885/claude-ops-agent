import AppKit
import NookCore
import SwiftUI

/// 조회 화면의 상태. 값은 없다(ItemOverview 는 값을 담지 않는다).
final class ItemViewModel: ObservableObject {
    @Published var itemID: UUID?
    @Published var overview: ItemOverview?
}

/// 항목을 열면 먼저 뜨는 조회 화면 (#1485). 필드 이름 · 용도 · 값은 가림 · 참조 · 어댑터 · 위임 · 인증 방식 유무 · 터널.
/// 「수정」은 편집 화면을 연다. 금고가 잠긴 뒤라면 그때 Touch ID 를 받는다(AppDelegate 가 EditorOpening 으로 정한다).
final class ItemViewWindowController: NSWindowController {
    private let model = ItemViewModel()

    init(edit: @escaping (UUID) -> Void) {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let view = ItemView(model: model, edit: { [weak self] in
            guard let id = self?.model.itemID else { return }
            edit(id)
        })
        window.contentView = NSHostingView(rootView: view)
    }

    required init?(coder: NSCoder) { nil }

    func present(_ item: VaultItem, in contents: VaultContents) {
        model.itemID = item.id
        model.overview = ItemOverview.make(item, in: contents, at: Date())
        window?.title = model.overview?.title ?? "항목"
        if let hosting = window?.contentView {
            hosting.layoutSubtreeIfNeeded()
            window?.setContentSize(hosting.fittingSize)
        }
        NSApp.activate(ignoringOtherApps: true)
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 편집 화면을 열면 조회 화면은 닫는다. 저장 뒤에는 다시 연다.
    func dismiss() {
        window?.close()
    }
}

private struct ItemView: View {
    @ObservedObject var model: ItemViewModel
    let edit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            if let overview = model.overview {
                GlassCard {
                    SectionTitle(overview.title)
                    LabeledRow("종류") { Text(overview.kind).textStyle(.note) }
                    LabeledRow("어댑터") { Text(overview.adapter).textStyle(.note) }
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
                            Text(ItemOverview.hiddenValue)
                                .textStyle(.note)
                            Spacer()
                            if let reference = field.reference {
                                Text(reference)
                                    .textStyle(.badge)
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
                    Button("수정", action: edit)
                        .buttonKind(.primary)
                        .disabled(overview.deletion != nil)
                        .help("편집 화면을 엽니다. 금고가 잠겨 있으면 Touch ID 를 받습니다")
                }
            }
        }
        .padding(Space.screen)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
