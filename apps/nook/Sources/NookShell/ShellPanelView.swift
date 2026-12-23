import NookModules
import NookUI
import SwiftUI

/// 셸 팝오버가 보여 주는 상태. 모듈의 내용은 담지 않는다. 모듈이 알린 상태 한 줄뿐이다.
final class ShellModel: ObservableObject {
    @Published var tab = PanelTab.home
    @Published var installed: [Module] = []
    /// 모듈 id → 모듈이 알린 상태. 모듈이 끝나면 지운다.
    @Published var statuses: [String: ModuleStatus] = [:]
    /// 진행 중인 설치 · 삭제.
    @Published var job: ModuleJobWatch?
    @Published var failure: ModuleFailure?
    /// 삭제할지 확인받는 중인 모듈.
    @Published var confirming: Module?
    /// Nook 전체를 삭제할지 확인받는 중 (#1565).
    @Published var confirmingUninstall = false
    @Published var uninstallFailure: String?
    /// 공개된 최신 버전이 더 높을 때만 있다. 있으면 업데이트 버튼이 보인다.
    @Published var available: AppUpdate?
    /// 업데이트하는 동안 지금 하는 일. 있으면 버전 자리에 움직이는 점과 함께 보인다.
    @Published var updateProgress: String?
    /// 업데이트 버튼을 누른 뒤의 결과. 있으면 버전 자리에 보인다.
    @Published var updateNotice: String?
    /// 모듈 id → 지금 쓰는 단축키 표시 (#1552).
    @Published var hotKeyLabels: [String: String] = [:]
    /// 기본값에서 바꾼 단축키의 모듈 id.
    @Published var customHotKeys: Set<String> = []
    /// 새 단축키를 기다리는 모듈.
    @Published var recording: Module?
    /// 단축키를 바꾸지 못한 이유.
    @Published var hotKeyNotice: ModuleFailure?
    /// 업데이트 뒤 아직 확인하지 않은 바뀐 점. 있으면 홈 맨 위에 보인다 (#1552).
    @Published var notes: ReleaseNotes?

    /// 메뉴 막대에 보일 항목과 Monitor 화면에 보일 값 (#1562). 값은 그 화면을 보는 동안만 바뀐다.
    @Published var metrics = MetricSelection()
    @Published var sample: MetricSample?
    @Published var interval = MetricInterval.standard

    /// 떠 있지 않은 모듈의 상태 문구. 보일 항목을 모두 끄면 Monitor 는 일부러 끝나 있다.
    func stoppedText(_ module: Module) -> String {
        module == .monitor && metrics.shown.isEmpty ? "보일 항목이 없어 측정하지 않습니다" : "실행 중이 아닙니다"
    }

    func hotKeyLabel(_ module: Module) -> String { hotKeyLabels[module.id] ?? module.hotKey?.label ?? "" }
}

struct ModuleFailure: Equatable {
    let module: Module
    let text: String
}

/// 팝오버의 버튼이 부르는 동작. 실제 처리는 ShellDelegate 가 맡는다.
struct ShellActions {
    let select: (PanelTab) -> Void
    let open: (Module) -> Void
    /// 모듈 설정을 연다(앱 화면의 톱니바퀴, #1552).
    let settings: (Module) -> Void
    let install: (Module) -> Void
    let remove: (Module) -> Void
    /// 안의 앱까지 Nook 을 모두 삭제한다 (#1565).
    let uninstall: () -> Void
    let update: () -> Void
    /// 새 버전이 있는지 바로 확인 (#1558).
    let checkUpdate: () -> Void
    let quit: () -> Void
    /// 단축키 녹화 시작 · 취소 · 기본값으로 (#1552).
    let recordHotKey: (Module) -> Void
    let cancelRecording: () -> Void
    let resetHotKey: (Module) -> Void
    /// 메뉴 막대에 보일 항목 켜고 끄기 (#1562).
    let toggleMetric: (Metric) -> Void
    let setInterval: (MetricInterval) -> Void
    /// 바뀐 점 확인 · 전체 변경 기록 열기 (#1552).
    let confirmNotes: () -> Void
    let openChangelog: () -> Void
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
        .frame(width: Column.panel)
    }

    /// 앱 화면: 탭 줄 아래 머리(AppHeader)는 Secrets 팝오버와 같은 자리 · 같은 부품이고, 그 아래 카드에 상태 · 단축키 · 시작이 있다 (#1552).
    @ViewBuilder
    private func modulePage(_ module: Module) -> some View {
        AppHeader(icon: ModuleIcon.image(for: module), symbol: module.symbol, name: module.name, summary: module.summary)
        GlassCard {
            StatusLine(module: module, status: model.statuses[module.id], stopped: model.stoppedText(module))
            if module == .monitor {
                metricToggles
                intervalPicker
            }
            if let openTitle = module.openTitle { startLine(module, openTitle) }
            if let notice = model.hotKeyNotice, notice.module == module {
                Text(notice.text)
                    .textStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 메뉴 막대에 보일 항목 (#1562). 둘 다 끄면 Nook 아이콘만 남는다.
    @ViewBuilder
    private var metricToggles: some View {
        Text("메뉴 막대에 보일 항목")
            .textStyle(.note)
        VStack(spacing: Space.hairline) {
            ForEach(Metric.allCases) { metric in
                MetricToggle(metric, value: model.sample?.text(metric), isOn: model.metrics.shown.contains(metric)) {
                    actions.toggleMetric(metric)
                }
            }
        }
    }

    private var intervalPicker: some View {
        HStack(spacing: Space.group) {
            Text("갱신 주기")
                .textStyle(.note)
            Spacer()
            Picker("갱신 주기", selection: Binding(get: { model.interval }, set: actions.setInterval)) {
                ForEach(MetricInterval.allCases) { Text($0.name).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    /// 단축키 · 시작 버튼 · 설정. 주 동작이 있는 앱만 보인다.
    private func startLine(_ module: Module, _ openTitle: String) -> some View {
        HStack(spacing: Space.group) {
            if model.recording == module {
                Text("새 단축키를 누르세요")
                    .textStyle(.note)
                Button("취소", action: actions.cancelRecording)
                    .buttonKind(.secondary)
            } else {
                Text("단축키 \(model.hotKeyLabel(module))")
                    .textStyle(.note)
                Button("바꾸기") { actions.recordHotKey(module) }
                    .buttonKind(.secondary)
                    .help("누른 키 조합을 이 앱의 단축키로 씁니다. Esc 는 취소입니다")
                // 한 줄에 들어가도록 기본값으로 돌아가기는 아이콘이다 (#1552).
                if model.customHotKeys.contains(module.id), let hotKey = module.hotKey {
                    IconButton(.restore, help: "기본 단축키 \(hotKey.label) 로 돌아갑니다") { actions.resetHotKey(module) }
                }
            }
            // 모든 앱이 같은 줄이다: 단축키 · 시작 버튼 · 설정 톱니바퀴 (#1552). 설정은 그 앱을 시작하지 않아도 열린다.
            Spacer()
            Button(openTitle) { actions.open(module) }
                .buttonKind(.primary)
            IconButton(.settings, help: "\(module.name) 설정") { actions.settings(module) }
        }
    }

    @ViewBuilder
    private var homePage: some View {
        if let notes = model.notes {
            GlassCard { NotesCard(notes: notes, actions: actions) }
        }
        if model.installed.isEmpty {
            Text("설치된 앱이 없습니다. 필요한 것만 설치하세요")
                .textStyle(.note)
                .padding(.horizontal, Space.hairline)
        }
        ForEach(Module.all) { module in
            GlassCard { ModuleRow(module: module, model: model, actions: actions) }
        }
        if UninstallCard.isShown(model) {
            GlassCard { UninstallCard(model: model, actions: actions) }
        }
        footer
    }

    /// 업데이트 버튼에 지금 버전이 있으면 따로 적지 않는다. 둘 다 두면 버튼 글자가 잘린다 (#1565).
    private var versionLine: String? { model.available == nil ? "버전 \(AppUpdater.installedVersion ?? "-")" : nil }

    private var footer: some View {
        HStack(spacing: Space.group) {
            if let progress = model.updateProgress {
                ProgressText(progress)
            } else if let line = model.updateNotice ?? versionLine {
                Text(line)
                    .textStyle(.fine)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let update = model.available {
                Button("\(update.installed.description) → \(update.available.description) 업데이트", action: actions.update)
                    .buttonKind(.callToAction)
                    .fixedSize()
            } else if model.updateProgress == nil {
                IconButton(.refresh, help: "업데이트 확인", action: actions.checkUpdate)
            }
            Spacer()
            Button("Nook 삭제") { model.confirmingUninstall = true }
                .buttonKind(.secondary)
                .disabled(model.job != nil || model.updateProgress != nil)
            Button("종료", action: actions.quit)
                .buttonKind(.secondary)
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, Space.hairline)
    }
}

/// 모듈의 기호 · 이름 · 하는 일. 설치하기 전에는 필요한 권한도 보인다.
/// 홈의 앱 목록 줄 제목. 앱 화면의 머리는 AppHeader 다.
private struct ModuleTitle: View {
    let module: Module
    var showsPermission = false

    var body: some View {
        HStack(spacing: Space.group) {
            AppIconView(icon: ModuleIcon.image(for: module), symbol: module.symbol, size: AppIconSize.row)
            VStack(alignment: .leading, spacing: Space.hairline) {
                SectionTitle(module.name)
                Text(module.summary)
                    .textStyle(.note)
                if showsPermission {
                    Text("필요한 권한: \(module.permission ?? "없음")")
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
    /// 떠 있지 않을 때의 문구.
    let stopped: String

    var body: some View {
        HStack(spacing: Space.row) {
            StatusDot(light, name: text)
            Text(text)
                .textStyle(status?.level == .attention ? .warning : .note)
        }
    }

    private var text: String {
        status?.text ?? (ModuleLauncher.isRunning(module) ? "상태를 확인하는 중" : stopped)
    }

    private var light: StatusLight {
        switch status?.level {
        case .ok: return .on
        case .attention: return .alert
        case .idle, nil: return .off
        }
    }
}

/// 홈의 모듈 하나. 설치했으면 상태 · 열기 · 삭제, 아니면 필요한 권한 · 설치다. 확인과 진행도 같은 자리에서 보인다.
/// 확인을 대화상자로 띄우면 팝오버가 포커스를 잃고 닫힌다.
private struct ModuleRow: View {
    let module: Module
    @ObservedObject var model: ShellModel
    let actions: ShellActions

    private var isInstalled: Bool { model.installed.contains(module) }
    private var isWorking: Bool { model.job?.request.module == module.id }
    /// 떠 있으면 모듈이 알린 실행 중 버전, 아니면 설치 자리의 버전이다 (#1558). 떠 있는데 아직 알리지 않았으면 비워 둔다.
    private var version: ModuleVersionLine? {
        let status = model.statuses[module.id]
        if status == nil, ModuleLauncher.isRunning(module) { return nil }
        return .of(status: status, installed: ModuleLauncher.installedVersion(module), shell: AppUpdater.installedVersion)
    }

    var body: some View {
        HStack(spacing: Space.group) {
            ModuleTitle(module: module, showsPermission: !isInstalled)
            Spacer()
            if !isInstalled || isWorking { control }
        }
        // 확인받는 동안에는 아래 줄의 「삭제」 하나만 보인다.
        if isInstalled, !isWorking, model.confirming != module {
            HStack(spacing: Space.group) {
                StatusLine(module: module, status: model.statuses[module.id], stopped: model.stoppedText(module))
                if let version { Text(version.text).textStyle(version.isMismatch ? .warning : .fine) }
                Spacer()
                control
            }
            if version?.isMismatch == true {
                reinstallLine(ModuleVersionLine.mismatchHelp)
            }
        }
        if model.confirming == module {
            confirmation
        }
        if let failure = model.failure, failure.module == module {
            if isInstalled { reinstallLine(failure.text) } else { Text(failure.text).textStyle(.warning) }
        }
    }

    /// 앱이 잘못됐을 때의 길. 삭제하면 저장한 내용까지 지워지므로, 앱만 새로 바꾸는 버튼을 함께 둔다 (#1565).
    private func reinstallLine(_ text: String) -> some View {
        HStack(spacing: Space.group) {
            Text(text)
                .textStyle(.warning)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("다시 설치") { actions.install(module) }
                .buttonKind(.secondary)
                .disabled(model.job != nil)
        }
    }

    @ViewBuilder
    private var control: some View {
        if let request = model.job?.request, request.module == module.id {
            HStack(spacing: Space.row) {
                ProgressView()
                    .controlSize(.small)
                Text(request.action == .install ? "설치 중" : "삭제 중")
                    .textStyle(.note)
            }
            .fixedSize()
        } else if isInstalled {
            if let openTitle = module.openTitle {
                Button(openTitle) { actions.open(module) }
                    .buttonKind(.secondary)
            }
            Button("삭제") { model.confirming = module }
                .buttonKind(.secondary)
                .disabled(model.job != nil)
        } else {
            Button("설치") { actions.install(module) }
                .buttonKind(.secondary)
                .disabled(model.job != nil)
        }
    }

    private var confirmation: some View {
        RemovalConfirmation(title: "\(module.name) 를 삭제하시겠습니까?", detail: "저장한 내용과 설정도 함께 삭제합니다. 되살릴 수 없습니다",
                            confirm: { actions.remove(module) }, cancel: { model.confirming = nil })
    }
}

/// 삭제 확인 (docs/removal-policy.md, #1565). 안의 앱도 Nook 도 같은 물음과 같은 버튼이다.
private struct RemovalConfirmation: View {
    let title: String
    let detail: String
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: Space.group) {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(title)
                    .textStyle(.note)
                Text(detail)
                    .textStyle(.fine)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("삭제", action: confirm)
                .buttonKind(.secondary)
            Button("취소", action: cancel)
                .buttonKind(.secondary)
        }
    }
}

/// Nook 전체 삭제 (#1565). 확인 · 진행 · 실패를 홈 아래의 같은 자리에서 보인다.
private struct UninstallCard: View {
    @ObservedObject var model: ShellModel
    let actions: ShellActions

    static func isShown(_ model: ShellModel) -> Bool {
        model.confirmingUninstall || model.uninstallFailure != nil || model.job?.request.action == .uninstall
    }

    var body: some View {
        if model.job?.request.action == .uninstall {
            HStack(spacing: Space.row) {
                ProgressView()
                    .controlSize(.small)
                Text("Nook 삭제 중")
                    .textStyle(.note)
            }
        } else if model.confirmingUninstall {
            RemovalConfirmation(title: "Nook 을 삭제하시겠습니까?", detail: "안의 앱과 저장한 암호 · 설정도 함께 삭제합니다. 되살릴 수 없습니다",
                                confirm: actions.uninstall, cancel: { model.confirmingUninstall = false })
        } else if let failure = model.uninstallFailure {
            Text(failure)
                .textStyle(.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 업데이트 뒤 처음 한 번 보이는 바뀐 점 (#1552). 확인을 누를 때까지 홈 맨 위에 남는다.
private struct NotesCard: View {
    let notes: ReleaseNotes
    let actions: ShellActions

    var body: some View {
        SectionTitle("Nook \(notes.version) 바뀐 점")
        ForEach(notes.products, id: \.name) { product in
            VStack(alignment: .leading, spacing: Space.tight) {
                if !product.name.isEmpty {
                    Text(product.name)
                        .textStyle(.subsectionTitle)
                }
                group("기능 추가 및 개선", product.features)
                group("버그 수정", product.fixes)
            }
        }
        HStack(spacing: Space.group) {
            Button("전체 변경 기록", action: actions.openChangelog)
                .buttonKind(.secondary)
            Spacer()
            Button("확인", action: actions.confirmNotes)
                .buttonKind(.primary)
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(title)
                    .textStyle(.fine)
                ForEach(items, id: \.self) { item in
                    Text("• \(item)")
                        .textStyle(.note)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// 앱의 아이콘 (#1552). 셸 번들 안 모듈(Resources/Modules/<id>.nookmodule)의 아이콘 파일이다. Secrets 팝오버의 머리와 같은 파일을 같은 방식으로 읽는다.
private enum ModuleIcon {
    static func image(for module: Module) -> NSImage? {
        AppIconImage.of(bundle: Bundle.main.resourceURL?.appendingPathComponent("Modules/\(module.id).nookmodule"))
    }
}
