import AppKit
import NookCore
import NookKeychain
import NookUI
import SwiftUI

/// 이관 화면의 상태. 계획 · 결과에는 항목 이름 · 칸 이름 · 키 이름 · 개수만 있고 값은 없다.
final class ImportModel: ObservableObject {
    enum Origin: String, CaseIterable {
        case service, previousApp

        var label: String {
            switch self {
            case .service: return "키체인 서비스"
            case .previousApp: return "이전 암호 앱 항목"
            }
        }
    }

    @Published var origin = Origin.service
    @Published var serviceName = ""
    @Published var plan: ImportPlan?
    @Published var result: ImportResult?
    @Published var message: String?
}

/// 키체인에서 가져오기 창 (docs/design/secrets.md 「흐름」 이관, #1469). 앱이 키체인을 직접 읽고 에이전트를 거치지 않는다.
/// 목록 읽기는 키 이름만 읽고, 값은 「옮기기」를 누른 뒤에만 읽는다. 앱은 원래 키체인 항목을 지우지 않는다.
final class ImportWindowController: NSWindowController {
    private let vault: VaultFile
    private let reader = KeychainImportReader()
    private let model = ImportModel()
    /// 옮긴 뒤 부른다. 앱은 팝오버 목록을 새로 읽는다.
    var onFinish: (() -> Void)?

    init(vault: VaultFile) {
        self.vault = vault
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "키체인에서 가져오기"
        super.init(window: window)
        let view = ImportView(model: model, readList: { [weak self] in self?.readList() }, move: { [weak self] in self?.move() })
        window.contentView = NSHostingView(rootView: view)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        model.plan = nil
        model.result = nil
        model.message = nil
        fitWindow()
        window?.center()
        window?.moveToFocusedScreen()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private var origin: ImportOrigin {
        switch model.origin {
        case .service: return .service(model.serviceName)
        case .previousApp: return .previousApp
        }
    }

    /// 키 이름만 읽어 항목 · 칸 이름을 보인다. 값을 복호화하지 않아 확인 대화상자가 뜨지 않는다.
    private func readList() {
        model.result = nil
        model.message = nil
        do {
            model.plan = try KeychainImport.plan(origin, source: reader)
            AppLog.result("import-list", host: nil, code: "ok")
        } catch {
            model.plan = nil
            model.message = Self.reason(error)
            AppLog.result("import-list", host: nil, code: LogCode(error: error))
        }
        fitWindow()
    }

    /// 금고를 열고(잠겨 있으면 Touch ID) 값을 읽어 한 번에 저장한다. 키마다 키체인 확인 대화상자가 뜰 수 있다.
    private func move() {
        guard let plan = model.plan else { return }
        model.message = nil
        do {
            let result = try KeychainImport.run(plan, source: reader, vault: vault)
            model.result = result
            model.plan = nil
            AppLog.result("import-run", host: nil, code: result.allowsDeletingSource ? "ok" : "partial")
        } catch {
            model.message = Self.reason(error)
            AppLog.result("import-run", host: nil, code: LogCode(error: error))
        }
        fitWindow()
        onFinish?()
    }

    private func fitWindow() {
        guard let hosting = window?.contentView else { return }
        hosting.layoutSubtreeIfNeeded()
        window?.setContentSize(hosting.fittingSize)
    }

    private static func reason(_ error: Error) -> String {
        switch error {
        case KeychainImport.Rejection.emptyService:
            return "키체인 서비스 이름을 넣어 주세요."
        case KeychainImport.Rejection.previousAppService:
            return "이전 암호 앱 항목은 「이전 암호 앱 항목」에서 옮깁니다."
        case VaultFile.Failure.notSetUp:
            return "금고가 없습니다. 설정의 「금고」 섹션에서 먼저 만드세요."
        case let failure as KeychainReadFailure:
            return "키체인 목록을 읽지 못했습니다 (상태 \(failure.status))."
        case is EnclaveFailure:
            return "금고를 열지 못했습니다. 아무것도 옮기지 않았습니다."
        default:
            return "옮기지 못했습니다. 아무것도 저장하지 않았습니다."
        }
    }
}

/// 이관 화면. 등록 화면과 같은 토큰 · 카드(GlassCard)를 쓴다.
private struct ImportView: View {
    @ObservedObject var model: ImportModel
    let readList: () -> Void
    let move: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            sourceCard
            if let plan = model.plan { previewCard(plan) }
            if let result = model.result { resultCard(result) }
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .textStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(Space.screen)
        .frame(width: 480)
    }

    private var sourceCard: some View {
        GlassCard {
            SectionTitle("어디서 가져오는가")
            Picker("", selection: $model.origin) {
                ForEach(ImportModel.Origin.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            switch model.origin {
            case .service:
                TextField("키체인 서비스 이름", text: $model.serviceName)
                note("키 이름(계정)의 마지막 / 앞이 항목, 뒤가 필드입니다. example/dev/api-key → 환경 example · 이름 dev 의 필드 api-key, team/api-key → 이름 team 의 필드 api-key. / 가 없으면 필드 이름은 「값」입니다.")
            case .previousApp:
                note("이전 버전이 키체인에 둔 호스트 · 아이디 · 암호를 웹 목적지 항목(필드 아이디 · 암호)으로 옮깁니다. 회전 보류는 옮기지 않습니다.")
            }
            HStack {
                Spacer()
                Button("목록 읽기", action: readList)
                    .buttonKind(.standard)
                    .disabled(model.origin == .service && model.serviceName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func previewCard(_ plan: ImportPlan) -> some View {
        GlassCard {
            SectionTitle("옮길 항목 \(plan.items.count)개 · 키 \(plan.keyCount)개")
            if plan.items.isEmpty && plan.unusableKeys.isEmpty {
                note("옮길 키가 없습니다.")
            }
            ScrollArea {
                VStack(alignment: .leading, spacing: Space.row) {
                    ForEach(plan.items.indices, id: \.self) { index in
                        plannedRow(index)
                    }
                }
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: plan.items.count <= 5)
            if !plan.unusableKeys.isEmpty {
                warning("옮길 수 없는 키 \(plan.unusableKeys.count)개: " + plan.unusableKeys.map { Self.keyText($0.account) }.joined(separator: ", "))
            }
            if !plan.repairAccounts.isEmpty {
                note("중단된 접근 목록 되돌리기 흔적 \(plan.repairAccounts.count)개는 옮기지 않는다(\(plan.repairAccounts.joined(separator: ", "))).")
            }
            if !plan.pendingAccounts.isEmpty {
                warning("회전 보류 \(plan.pendingAccounts.count)개는 옮기지 않는다(\(plan.pendingAccounts.joined(separator: ", "))). 목적지에서 새 값으로 바꿨다면 옮긴 뒤 그 항목을 수정해 새 값을 넣는다.")
            }
            note("「옮기기」를 누르면 금고를 열고(잠겨 있으면 Touch ID) 키마다 값을 읽는다. 다른 프로그램이 만든 항목이라 macOS 가 키마다 Nook Secrets 의 키체인 접근을 묻는 대화상자를 띄울 수 있다. 키체인 암호를 물으면 넣고 「허용」을 누른다. 「항상 허용」은 누르지 않는다. 거부한 키는 결과에 남고 나머지는 계속 옮긴다.")
            HStack {
                Spacer()
                Button("옮기기", action: move)
                    .buttonKind(.primary)
                    .disabled(plan.items.isEmpty)
            }
        }
    }

    private func plannedRow(_ index: Int) -> some View {
        let item = model.plan.flatMap { $0.items.indices.contains(index) ? $0.items[index] : nil }
        let environment = Binding(
            get: { model.plan.flatMap { $0.items.indices.contains(index) ? $0.items[index].environment : nil } ?? "" },
            set: { if model.plan?.items.indices.contains(index) == true { model.plan?.items[index].environment = $0 } })
        return HStack(alignment: .firstTextBaseline, spacing: Space.row) {
            TextField("환경", text: environment)
                .frame(width: 80)
                .help("항목의 환경. 고쳐도 이름은 그대로다")
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(item?.reference ?? "")
                    .textStyle(.emphasis)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item?.reference ?? "")
                Text("원래 키 \(item?.keys.map(\.account).joined(separator: ", ") ?? "") · 필드 \(item?.fieldNames.joined(separator: ", ") ?? "") · \(item?.destination.label ?? "")")
                    .textStyle(.note)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func resultCard(_ result: ImportResult) -> some View {
        GlassCard {
            SectionTitle("결과")
            Text("원래 키 \(result.originalKeys) · 옮긴 키 \(result.movedKeys)(필드 \(result.movedFields)) · 이미 있어 건너뜀 \(result.skippedKeys) · 실패 \(result.failures.count)")
                .textStyle(.emphasis)
            if !result.skippedItems.isEmpty {
                note("같은 환경 · 이름이 금고에 있어 건너뛴 항목: " + result.skippedItems.joined(separator: ", "))
            }
            ForEach(result.failures.indices, id: \.self) { index in
                Text("\(Self.keyText(result.failures[index].account)): \(Self.reasonText(result.failures[index].reason))")
                    .textStyle(.warning)
            }
            if !result.repairAccounts.isEmpty {
                note("중단된 접근 목록 되돌리기 흔적이라 옮기지 않고 건너뜀으로 셈: " + result.repairAccounts.joined(separator: ", "))
            }
            if !result.pendingAccounts.isEmpty {
                warning("회전 보류 \(result.pendingAccounts.count)개는 옮기지 않았다. 확인이 끝나면 보류 서비스 \(KeychainImport.previousAppPendingService) 도 지운다.")
            }
            if result.allowsDeletingSource {
                Label("모두 금고에 있다. 원래 키체인 항목을 지워도 된다. 지울 서비스: \(result.service)", systemImage: "checkmark.circle")
                    .textStyle(.success)
                    .fixedSize(horizontal: false, vertical: true)
                note("앱은 원래 항목을 지우지 않는다. 키체인 접근에서 그 서비스의 항목을 직접 지운다.")
            } else {
                warning("옮긴 수와 원래 수가 맞지 않거나 실패가 있어 원래 키체인 항목을 지우지 않는다. 실패를 고치고 다시 옮기면 이미 옮긴 항목은 건너뛴다.")
            }
        }
    }

    private static func keyText(_ account: String) -> String {
        account.isEmpty ? "(빈 이름)" : account
    }

    private static func reasonText(_ reason: KeyFailure.Reason) -> String {
        switch reason {
        case .unsplittableName: return "이름의 조각이 비어 항목 · 필드로 나눌 수 없음"
        case .invalidHost: return "호스트 이름 규칙을 벗어남"
        case .denied: return "확인 대화상자에서 거부함"
        case .missing: return "키가 없어짐"
        case .readFailed(let status): return "읽지 못함 (상태 \(status))"
        case .notText: return "값이 글자가 아님"
        case .notCredential: return "아이디 · 암호 형식이 아님"
        case .orphanRepair: return "원래 키 없이 되돌리기 흔적만 남음 — 키체인 접근으로 직접 확인"
        case .otherKeyFailed: return "같은 항목의 다른 키가 실패해 항목째 옮기지 않음"
        case .rejected: return "항목 검사에 걸림 (필드 이름이 겹치는 등)"
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .textStyle(.note)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .textStyle(.warning)
            .fixedSize(horizontal: false, vertical: true)
    }
}
