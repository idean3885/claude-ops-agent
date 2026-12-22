import NookModules
import SwiftUI

/// 팝오버 맨 위의 탭 줄 (#1488). 셸과 모듈이 각자 자기 팝오버에 같은 줄을 그려, 프로세스가 달라도 한 화면으로 보인다.
/// 홈이 맨 왼쪽이고 설치된 모듈이 이어진다. 톱니바퀴는 Nook 자체의 설정이 생길 때 오른쪽 끝에 둔다.
public struct PanelTabs: View {
    private let installed: [Module]
    private let selected: PanelTab
    private let select: (PanelTab) -> Void

    public init(installed: [Module], selected: PanelTab, select: @escaping (PanelTab) -> Void) {
        self.installed = installed
        self.selected = selected
        self.select = select
    }

    public var body: some View {
        HStack(spacing: Space.tight) {
            tab(.home, name: "홈") { Image(systemName: "house") }
            ForEach(installed) { module in
                // 앱 탭의 기호는 앱 아이콘과 같은 그림이다 (#1552).
                tab(.module(module), name: module.name) {
                    if let glyph = AppGlyphIcon.make(module) {
                        Image(nsImage: glyph)
                    } else {
                        Image(systemName: module.symbol)
                    }
                }
            }
            Spacer()
        }
    }

    private func tab<Icon: View>(_ tab: PanelTab, name: String, @ViewBuilder icon: () -> Icon) -> some View {
        let isSelected = tab == selected
        let icon = icon()
        return Button { select(tab) } label: {
            HStack(spacing: Space.tight) {
                icon
                Text(name).textStyle(.emphasis)
            }
            .padding(.horizontal, Space.group)
            .padding(.vertical, Space.tight)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous)
                .fill(isSelected ? Palette.selectedFill : Color.clear))
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .help(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
