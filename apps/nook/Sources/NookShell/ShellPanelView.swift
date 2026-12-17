import NookModules
import NookUI
import SwiftUI

/// 셸 팝오버가 보여 주는 상태. 모듈의 내용은 담지 않는다. 모듈이 알린 상태 한 줄뿐이다.
final class ShellModel: ObservableObject {
    @Published var tab = PanelTab.home
    @Published var installed: [Module] = []
    /// 모듈 id → 모듈이 알린 상태. 모듈이 끝나면 지운다.
    @Published var statuses: [String: ModuleStatus] = [:]
    /// 진행 중인 설치 · 제거.
    @Published var job: ModuleJobWatch?
    @Published var failure: ModuleFailure?
    /// 제거할지 확인받는 중인 모듈.
    @Published var confirming: Module?
    /// 플러그인 설치본이 더 높을 때만 있다. 있으면 업데이트 버튼이 보인다.
    @Published var available: AppUpdate?
    /// 공개된 새 버전. 플러그인 설치본으로 바로 업데이트할 수 있으면 비어 있다.
    @Published var newer: AppUpdate?
    /// 플러그인 설치본으로 설치했는데 플러그인이 아직 이전 버전이다.
    @Published var waitsForPlugin = false
    /// 업데이트 버튼을 누른 뒤의 진행 · 결과. 있으면 버전 자리에 보인다.
    @Published var updateNotice: String?
}

struct ModuleFailure: Equatable {
    let module: Module
    let text: String
}

/// 팝오버의 버튼이 부르는 동작. 실제 처리는 ShellDelegate 가 맡는다.
struct ShellActions {
    let select: (PanelTab) -> Void
    let open: (Module) -> Void
    let install: (Module) -> Void
    let remove: (Module) -> Void
    let update: () -> Void
    let copyUpdateCommand: () -> Void
    let quit: () -> Void
}

/// 셸 팝오버 (#1488). 맨 위 탭 줄 아래에 고른 탭의 화면을 보인다. 자기 팝오버를 그리는 모듈의 탭은 그 모듈이 띄운다.
struct ShellPanelView: View {
    @ObservedObject var model: ShellModel
    let actions: ShellActions

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            PanelTabs(installed: model.installed, selected: model.tab, select: actions.select)
            switch model.tab {
            case .module(let module): modulePage(module)
            case .home: homePage
            }
        }
        .padding(Space.screen)
        // Secrets 의 팝오버와 같은 폭이다. 탭을 바꿔도 같은 자리에 같은 폭으로 보인다.
        .frame(width: 420)
    }

    private func modulePage(_ module: Module) -> some View {
        GlassCard {
            ModuleTitle(module: module)
            StatusLine(module: module, status: model.statuses[module.id])
            HStack(spacing: Space.group) {
                Text("단축키 \(module.hotKey.label)")
                    .textStyle(.note)
                Spacer()
                Button(module.openTitle) { actions.open(module) }
                    .buttonKind(.primary)
            }
        }
    }

    @ViewBuilder
    private var homePage: some View {
        if model.installed.isEmpty {
            Text("설치된 앱이 없습니다. 필요한 것만 설치하세요")
                .textStyle(.note)
                .padding(.horizontal, Space.hairline)
        }
        ForEach(Module.all) { module in
            GlassCard { ModuleRow(module: module, model: model, actions: actions) }
        }
        footer
    }

    private var footer: some View {
        HStack(spacing: Space.group) {
            Text(model.updateNotice ?? "버전 \(AppUpdater.installedVersion ?? "-")")
                .textStyle(.fine)
                .fixedSize(horizontal: false, vertical: true)
            if let update = model.available {
                Button("\(update.installed.description) → \(update.available.description) 업데이트", action: actions.update)
                    .buttonKind(.secondary)
            } else if let newer = model.newer {
                if model.waitsForPlugin {
                    Text("새 버전 \(newer.available.description) · ops-agent 플러그인을 업데이트하면 버튼이 보입니다")
                        .textStyle(.fine)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Button("새 버전 \(newer.available.description) 업데이트 명령 복사", action: actions.copyUpdateCommand)
                        .buttonKind(.secondary)
                        .help("새 버전을 받아 다시 설치하는 명령입니다. 터미널에 붙여 넣어 실행하세요")
                }
            }
            Spacer()
            Button("종료", action: actions.quit)
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, Space.hairline)
    }
}

/// 모듈의 기호 · 이름 · 하는 일. 설치하기 전에는 필요한 권한도 보인다.
private struct ModuleTitle: View {
    let module: Module
    var showsPermission = false

    var body: some View {
        HStack(spacing: Space.group) {
            Image(systemName: module.symbol)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: Space.hairline) {
                SectionTitle(module.name)
                Text(module.summary)
                    .textStyle(.note)
                if showsPermission {
                    Text("필요한 권한: \(module.permission)")
                        .textStyle(.fine)
                }
            }
        }
    }
}

/// 모듈이 알린 상태 한 줄. 알린 적이 없으면 떠 있는지만 보인다.
private struct StatusLine: View {
    let module: Module
    let status: ModuleStatus?

    var body: some View {
        HStack(spacing: Space.row) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(status?.text ?? (ModuleLauncher.isRunning(module) ? "상태를 확인하는 중" : "실행 중이 아닙니다"))
                .textStyle(status?.level == .attention ? .warning : .note)
        }
    }

    private var color: Color {
        switch status?.level {
        case .ok: return Palette.ok
        case .attention: return Palette.warning
        case .idle, nil: return Palette.muted
        }
    }
}

/// 홈의 모듈 하나. 설치했으면 상태 · 열기 · 제거, 아니면 필요한 권한 · 설치다. 확인과 진행도 같은 자리에서 보인다.
/// 확인을 대화상자로 띄우면 팝오버가 포커스를 잃고 닫힌다.
private struct ModuleRow: View {
    let module: Module
    @ObservedObject var model: ShellModel
    let actions: ShellActions

    private var isInstalled: Bool { model.installed.contains(module) }
    private var isWorking: Bool { model.job?.request.module == module.id }

    var body: some View {
        HStack(spacing: Space.group) {
            ModuleTitle(module: module, showsPermission: !isInstalled)
            Spacer()
            if !isInstalled || isWorking { control }
        }
        // 확인받는 동안에는 아래 줄의 「제거」 하나만 보인다.
        if isInstalled, !isWorking, model.confirming != module {
            HStack(spacing: Space.group) {
                StatusLine(module: module, status: model.statuses[module.id])
                Spacer()
                control
            }
        }
        if model.confirming == module {
            confirmation
        }
        if let failure = model.failure, failure.module == module {
            Text(failure.text)
                .textStyle(.warning)
        }
    }

    @ViewBuilder
    private var control: some View {
        if let request = model.job?.request, request.module == module.id {
            HStack(spacing: Space.row) {
                ProgressView()
                    .controlSize(.small)
                Text(request.action == .install ? "설치 중" : "제거 중")
                    .textStyle(.note)
            }
            .fixedSize()
        } else if isInstalled {
            Button(module.openTitle) { actions.open(module) }
                .buttonKind(.secondary)
            Button("제거") { model.confirming = module }
                .buttonKind(.secondary)
                .disabled(model.job != nil)
        } else {
            Button("설치") { actions.install(module) }
                .buttonKind(.secondary)
                .disabled(model.job != nil)
        }
    }

    private var confirmation: some View {
        HStack(spacing: Space.group) {
            Text(module == .secrets ? "제거할까요? 권한은 회수하고 금고와 백업은 남깁니다" : "제거할까요? 권한은 회수하고 설정은 남깁니다")
                .textStyle(.note)
            Spacer()
            Button("제거") { actions.remove(module) }
                .buttonKind(.secondary)
            Button("취소") { model.confirming = nil }
                .buttonKind(.secondary)
        }
    }
}
