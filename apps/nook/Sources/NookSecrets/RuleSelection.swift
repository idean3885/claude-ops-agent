import NookCore
import NookUI
import SwiftUI

/// 지금 선택한 생성 규칙 (#1458). 등록 · 수정 화면의 키마다 있는 「생성」이 같은 선택을 쓴다 (#1472).
/// 앱을 다시 켜면 기본 규칙으로 돌아간다. 프리셋은 대상이 기본 규칙을 거부할 때만 쓰는 예외라서다.
final class RuleSelection: ObservableObject {
    @Published private(set) var rules: [PasswordRule] = [.standard]
    @Published var selectedName = PasswordRule.standard.name
    /// 프리셋 파일을 읽지 못했거나 규칙 일부를 뺐을 때의 안내.
    @Published private(set) var notice: String?

    var selected: PasswordRule { rules.first { $0.name == selectedName } ?? .standard }

    /// 등록 화면을 열 때마다 프리셋 파일을 다시 읽는다. 선택한 규칙이 사라졌으면 기본으로 돌린다.
    func reload() {
        let loaded = PasswordRules.load()
        rules = loaded.rules
        notice = loaded.notice
        if !rules.contains(where: { $0.name == selectedName }) { selectedName = PasswordRule.standard.name }
    }
}
