import PasswordsCore
import SwiftUI

/// 지금 선택한 생성 규칙 (#1458). 팝오버의 회전과 등록 화면의 「생성」이 같은 선택을 쓴다.
/// 앱을 다시 켜면 기본 규칙으로 돌아간다. 프리셋은 대상이 기본 규칙을 거부할 때만 쓰는 예외라서다.
final class RuleSelection: ObservableObject {
    @Published private(set) var rules: [PasswordRule] = [.standard]
    @Published var selectedName = PasswordRule.standard.name
    /// 프리셋 파일을 읽지 못했거나 규칙 일부를 뺐을 때의 안내.
    @Published private(set) var notice: String?

    var selected: PasswordRule { rules.first { $0.name == selectedName } ?? .standard }

    /// 팝오버 · 등록 화면을 열 때마다 프리셋 파일을 다시 읽는다. 선택한 규칙이 사라졌으면 기본으로 돌린다.
    func reload() {
        let loaded = PasswordRules.load()
        rules = loaded.rules
        notice = loaded.notice
        if !rules.contains(where: { $0.name == selectedName }) { selectedName = PasswordRule.standard.name }
    }
}

/// 생성기 옆의 규칙 줄: 규칙 선택과 지금 규칙의 한 줄 표시.
struct RulePickerRow: View {
    @ObservedObject var selection: RuleSelection

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("생성 규칙")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Picker("생성 규칙", selection: $selection.selectedName) {
                    ForEach(selection.rules, id: \.name) { rule in
                        Text(rule.name).tag(rule.name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
                .help("대상이 기본 규칙을 거부할 때만 프리셋을 선택한다. 프리셋 파일: \(PasswordRules.fileURL.path)")
                Spacer(minLength: 0)
            }
            Text(selection.selected.summary)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice = selection.notice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
