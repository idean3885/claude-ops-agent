import AppKit
import PasswordsCore
import SwiftUI

/// 상단 바 팝오버가 보여 주는 상태. 값(아이디 · 암호)은 담지 않고 호스트 이름과 권한 상태만 담는다.
final class StatusPopoverModel: ObservableObject {
    enum HostList {
        case loaded([HostName])
        case unreadable
    }

    @Published var hosts: HostList = .loaded([])
    /// 회전을 시작해 새 암호가 보류 중인 호스트. 값은 담지 않는다 (#1422).
    @Published var pending: Set<HostName> = []
    /// 회전 동작의 결과 안내(복사함 · 확정함 · 실패). 호스트 이름만 담는다.
    @Published var rotationNotice: String?
    @Published var accessibilityTrusted = false
    /// 플러그인 설치본이 더 높을 때만 있다. 있으면 버전 줄이 업데이트 버튼이 된다.
    @Published var update: AppUpdate?
    /// 업데이트 버튼을 누른 뒤의 결과(대조 중 · 시작함 · 하지 않음과 사유). 있으면 버전 줄 자리에 보인다.
    @Published var updateNotice: String?
    /// 접근 목록이 넓어진 항목을 되돌렸거나 점검하지 못했을 때의 경고. 호스트 이름만 담는다.
    @Published var accessNotice: String?
}

/// 팝오버의 버튼이 부르는 동작. 실제 처리는 AppDelegate 가 맡는다.
struct StatusPopoverActions {
    let openRegister: () -> Void
    let delete: (HostName) -> Void
    let rotate: (HostName) -> Void
    let replace: (HostName) -> Void
    let copyPending: (HostName) -> Void
    let confirm: (HostName) -> Void
    let cancel: (HostName) -> Void
    let openAccessibilitySettings: () -> Void
    let update: () -> Void
    let quit: () -> Void
}

struct StatusPopoverView: View {
    @ObservedObject var model: StatusPopoverModel
    @ObservedObject var rules: RuleSelection
    let actions: StatusPopoverActions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            hotKeyCard
            hostsCard
            accessibilityCard
            footer
        }
        .padding(14)
        // 320 이면 사이트 이름만 가운데 다른 긴 호스트가 가운데 생략으로 같아 보였다. 40자 안팎이 한 줄에 들어가는 폭이다 (#1457).
        .frame(width: 420)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.6)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "key.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("MenubarPasswords")
                    .font(.headline)
                Text("서브도메인별 웹 로그인 암호를 단축키로 입력")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 2)
    }

    private var hotKeyCard: some View {
        GlassCard {
            HStack {
                Text("입력")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("⌃⌥⌘L")
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary))
            }
            Text("Return 암호 · Shift-Return 아이디+Tab+암호")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var hostsCard: some View {
        GlassCard {
            Text(hostsTitle)
                .font(.subheadline.weight(.semibold))
            RulePickerRow(selection: rules)
            if let notice = model.accessNotice {
                Label(notice, systemImage: "exclamationmark.shield")
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.rotationNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            hostsBody
        }
    }

    private var hostsTitle: String {
        switch model.hosts {
        case .loaded(let hosts): return "등록된 호스트 \(hosts.count)개"
        case .unreadable: return "등록된 호스트"
        }
    }

    @ViewBuilder
    private var hostsBody: some View {
        switch model.hosts {
        case .unreadable:
            Text("목록을 읽지 못했습니다")
                .font(.caption)
                .foregroundColor(.secondary)
        case .loaded(let hosts) where hosts.isEmpty:
            Text("아직 없습니다")
                .font(.caption)
                .foregroundColor(.secondary)
        case .loaded(let hosts):
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(hosts, id: \.self) { host in
                        HostRow(host: host, isPending: model.pending.contains(host), actions: actions)
                    }
                }
            }
            .frame(maxHeight: 160)
            .fixedSize(horizontal: false, vertical: hosts.count <= 6)
        }
    }

    private var accessibilityCard: some View {
        GlassCard {
            HStack {
                Circle()
                    .fill(model.accessibilityTrusted ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text("손쉬운 사용")
                    .font(.subheadline.weight(.semibold))
                Text(model.accessibilityTrusted ? "켜짐" : "꺼짐")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                if !model.accessibilityTrusted {
                    Button("설정 열기", action: actions.openAccessibilitySettings)
                        .controlSize(.small)
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            HStack {
                Button("항목 등록…", action: actions.openRegister)
                Spacer()
                Button("종료", action: actions.quit)
                    .keyboardShortcut("q", modifiers: .command)
            }
            versionLine
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 2)
    }

    /// 버전 줄 자리. 업데이트 결과가 있으면 그 문구, 없으면 「버전 X」. 설치본이 더 높으면 「X → Y 업데이트」 버튼을 함께 둔다.
    private var versionLine: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(model.updateNotice ?? "버전 \(AppUpdater.installedVersion ?? "-")")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let update = model.update {
                Button("\(update.installed.description) → \(update.available.description) 업데이트", action: actions.update)
                    .controlSize(.small)
            }
        }
    }
}

/// 호스트 한 줄. 보류 중이면 다시 복사 · 확정 · 취소, 아니면 회전 · 삭제를 보인다 (#1422).
/// 교체는 두 상태 모두에 둔다. 잘못 입력했거나 다른 사람이 바꾼 암호를 넣는 경로다 (#1426).
private struct HostRow: View {
    let host: HostName
    let isPending: Bool
    let actions: StatusPopoverActions

    var body: some View {
        HStack(spacing: 6) {
            Text(host.value)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
                // 그래도 잘리는 긴 이름은 마우스를 올리면 전체가 보인다 (#1457).
                .help(host.value)
            if isPending {
                Text("보류")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.orange)
            }
            Spacer()
            if isPending {
                icon("doc.on.doc", help: "새 암호 다시 복사") { actions.copyPending(host) }
                icon("checkmark.circle", help: "웹에서 바꿨으면 확정") { actions.confirm(host) }
                icon("xmark.circle", help: "회전 취소 (지금 암호 유지)") { actions.cancel(host) }
                icon("square.and.pencil", help: "교체: 아이디 · 암호 다시 입력") { actions.replace(host) }
            } else {
                icon("arrow.triangle.2.circlepath", help: "회전: 선택한 생성 규칙으로 새 암호를 만들어 복사") { actions.rotate(host) }
                icon("square.and.pencil", help: "교체: 아이디 · 암호 다시 입력") { actions.replace(host) }
                icon("trash", help: "삭제") { actions.delete(host) }
            }
        }
    }

    private func icon(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name) }
            .buttonStyle(.borderless)
            .help(help)
    }
}

/// 반투명 재질 카드. 모서리 12, 안쪽 여백 12, 옅은 테두리. 등록 화면도 같은 카드를 쓴다 (#1426).
struct GlassCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
