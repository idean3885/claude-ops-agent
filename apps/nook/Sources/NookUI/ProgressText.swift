import NookModules
import SwiftUI

/// 시간이 걸리는 일의 진행 문구. 뒤의 점이 1~5개로 계속 바뀌어 멈추지 않았음을 보인다. 점 자리는 미리 비워 두어 옆의 글자 · 버튼이 움직이지 않는다.
public struct ProgressText: View {
    let text: String

    public init(_ text: String) { self.text = text }

    public var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: Space.hairline) {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
            ZStack(alignment: .leading) {
                Text(String(repeating: ".", count: ProgressDots.longest)).hidden()
                TimelineView(.periodic(from: .now, by: ProgressDots.interval)) { Text(ProgressDots.text(at: $0.date)) }
            }
            .fixedSize()
        }
        .textStyle(.fine)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}
