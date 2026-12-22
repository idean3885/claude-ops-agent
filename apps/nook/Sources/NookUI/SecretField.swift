import NookDesign
import SwiftUI

/// 비밀 값 입력란. 기본은 가려져 있고, 옆의 눈 버튼으로 보이게 한다. 화면을 다시 열면 가려진 상태로 돌아간다.
/// mistakes 가 늘면 좌우로 짧게 흔들린다(macOS 로그인 화면과 같은 신호). 「동작 줄이기」를 켠 사람에게는 흔들지 않는다.
public struct SecretField: View {
    private let placeholder: String
    @Binding private var text: String
    private let mistakes: Int
    @State private var isRevealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ placeholder: String, text: Binding<String>, mistakes: Int = 0) {
        self.placeholder = placeholder
        self.mistakes = mistakes
        _text = text
    }

    public var body: some View {
        HStack(spacing: Space.row) {
            Group {
                if isRevealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textStyle(.code)
            ToggleIcon(isOn: isRevealed, on: .hide, off: .reveal, help: isRevealed ? "가리기" : "보기") { isRevealed.toggle() }
        }
        .modifier(Shake(progress: CGFloat(mistakes)))
        .animation(reduceMotion ? nil : .linear(duration: Duration.shake), value: mistakes)
    }
}

/// progress 가 1 늘 때마다 좌우로 세 번 흔들리고 제자리로 돌아온다.
private struct Shake: GeometryEffect {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: Space.group * sin(progress * .pi * 6), y: 0))
    }
}
