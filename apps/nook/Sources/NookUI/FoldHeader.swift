import NookDesign
import SwiftUI

/// 접고 펼치는 묶음 제목 (#1576). 상위가 하위보다 크고 진하며, 하위도 항목 이름과 배경으로 구분된다.
/// 줄 어디를 눌러도 접히고, 오른쪽 화살표가 누르면 갈 쪽을 보인다. 접은 동안에는 안에 든 항목 수가 보인다.
public struct FoldHeader: View {
    public enum Level { case parent, child }

    let title: String
    let level: Level
    let count: Int
    let folded: Bool
    let toggle: () -> Void

    public init(_ title: String, level: Level, count: Int, folded: Bool, toggle: @escaping () -> Void) {
        self.title = title
        self.level = level
        self.count = count
        self.folded = folded
        self.toggle = toggle
    }

    public var body: some View {
        Button(action: toggle) { label }
            .buttonStyle(.plain)
            .hoverHighlight()
            .help(folded ? "펼치기" : "접기")
            .accessibilityLabel("\(title), 항목 \(count)개")
            .accessibilityValue(folded ? "접힘" : "펼침")
    }

    private var label: some View {
        HStack(spacing: Space.row) {
            Text(title)
                .textStyle(level == .parent ? .categoryTitle : .subcategoryTitle)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if folded { Text("\(count)").textStyle(.note).monospacedDigit() }
            Image(systemName: (folded ? ActionIcon.moveDown : .moveUp).rawValue).textStyle(.fine)
        }
        .padding(.horizontal, Space.group)
        .padding(.vertical, level == .parent ? Space.tight : Space.hairline)
        .background(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous)
            .fill(level == .parent ? Palette.categoryFill : Palette.subcategoryFill))
        .contentShape(Rectangle())
    }
}
