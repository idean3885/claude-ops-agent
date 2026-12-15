import AppKit
import NookCore

/// 단축키 선택기. 단축키 시점의 앞 앱을 기억하고, 고른 항목을 그 앱이 그대로 앞일 때만 타이핑한다.
/// 항목 목록에서 Enter 는 입력 순서대로 입력하고, Tab 은 그 항목의 칸 목록(칸마다 입력 · 복사)을 연다 (#1466).
/// 타이핑은 자격 증명 전달 포트로 타이핑 어댑터에 요청한다(ADR-0053 「컴포넌트 다이어그램」 단축키 입력 → 판정 · 조립 → 포트, #1485).
final class PickerController: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let vault: VaultFile
    private let port: CredentialDeliveryPort
    private var panel: NSPanel?
    private let searchField = NSSearchField()
    private let table = NSTableView()
    private let hint = NSTextField(labelWithString: "")
    private var allItems: [VaultItem] = []
    private var shownItems: [VaultItem] = []
    /// 칸 목록을 연 항목. nil 이면 항목 목록이다.
    private var fieldsOf: VaultItem?
    private var remembered: NSRunningApplication?

    init(vault: VaultFile, port: CredentialDeliveryPort) {
        self.vault = vault
        self.port = port
        super.init()
    }

    func open() {
        remembered = NSWorkspace.shared.frontmostApplication
        do {
            allItems = PickerFlow.ordered(try vault.load().visibleItems, frontBundleID: remembered?.bundleIdentifier)
        } catch {
            AppLog.result("list", host: nil, code: LogCode(error: error))
            allItems = []
        }
        fieldsOf = nil
        searchField.stringValue = ""
        applyFilter()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // 앱을 활성화하지 않고 선택 창만 키 입력을 받게 한다. 활성화 요청은 macOS 14 부터 앞 앱이 양보해야
        // 이뤄져, 창은 떠도 키 입력이 앞 앱으로 갔다 (#1421). 앞 앱은 그대로 앞에 남는다.
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    private func makePanel() -> NSPanel {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                             styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "항목 입력"
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        searchField.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.width = 380
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        // 클릭해도 키 입력은 검색 칸에 남겨 Enter · ↑ ↓ 가 그대로 동작하게 한다. 더블클릭은 Enter 와 같다.
        table.refusesFirstResponder = true
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [searchField, scroll, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: Space.card, left: Space.card, bottom: Space.card, right: Space.card)
        panel.contentView = stack
        return panel
    }

    private func applyFilter() {
        shownItems = PickerFlow.filter(allItems, query: searchField.stringValue)
        reloadRows()
    }

    private func reloadRows() {
        hint.stringValue = fieldsOf == nil
            ? "Enter 입력 순서대로 · Tab 필드 하나 고르기 · Esc 닫기"
            : "\(fieldsOf.map(PickerFlow.label) ?? "") · Enter 실행 · Esc 항목 목록"
        table.reloadData()
        if rowCount > 0 { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    private var rowCount: Int {
        fieldsOf.map { PickerFlow.fieldActions($0).count } ?? shownItems.count
    }

    func controlTextDidChange(_ obj: Notification) {
        fieldsOf = nil
        applyFilter()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch PickerFlow.action(for: NSStringFromSelector(selector)) {
        case .choose:
            choose()
        case .openFields:
            openFields()
        case .back:
            if fieldsOf != nil {
                fieldsOf = nil
                reloadRows()
            } else {
                close(reactivate: true)
            }
        case .move(let delta):
            moveSelection(by: delta)
        case .none:
            return false
        }
        return true
    }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0 else { return }
        table.selectRowIndexes(IndexSet(integer: table.clickedRow), byExtendingSelection: false)
        choose()
    }

    private func moveSelection(by delta: Int) {
        guard rowCount > 0 else { return }
        let next = min(max(table.selectedRow + delta, 0), rowCount - 1)
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rowCount }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if let item = fieldsOf {
            return NSTextField(labelWithString: PickerFlow.fieldActions(item)[row].label)
        }
        return NSTextField(labelWithString: PickerFlow.label(shownItems[row]))
    }

    private func openFields() {
        guard fieldsOf == nil else { return }
        let row = table.selectedRow
        guard row >= 0, row < shownItems.count else { return }
        fieldsOf = shownItems[row]
        reloadRows()
    }

    private func choose() {
        let row = table.selectedRow
        guard row >= 0, row < rowCount else { return }
        if let item = fieldsOf {
            switch PickerFlow.fieldActions(item)[row] {
            case .type(let fieldName):
                // 파일 키는 칸 목록에 없지만, 목록과 금고가 어긋나도 타이핑 어댑터가 타이핑하지 않는다 (#1479).
                typeWhenFront(item, action: "type-field", arguments: [fieldName])
            case .copy(let fieldName):
                copy(item, fieldName: fieldName)
            }
            return
        }
        typeWhenFront(shownItems[row], action: "type", arguments: [])
    }

    /// 칸 하나를 복사한다. 타이핑이 아니라서 앞 앱 대조 없이 복사하고 앞 앱으로 돌아간다.
    private func copy(_ item: VaultItem, fieldName: String) {
        let host = item.destination.webHost
        close(reactivate: true)
        guard let contents = try? vault.load(), let stored = contents.item(id: item.id), stored.deletedAt == nil,
              let field = stored.field(named: fieldName).flatMap({ try? contents.resolved($0) }) else {
            AppLog.result("copy-field", host: host, code: "not-found")
            return
        }
        SecretClipboard.copyField(field)
        AppLog.result("copy-field", host: host, code: "ok")
    }

    private func typeWhenFront(_ item: VaultItem, action: String, arguments: [String]) {
        let host = item.destination.webHost
        guard let target = remembered else {
            AppLog.result("type", host: host, code: "no-front-app")
            close(reactivate: false)
            return
        }
        close(reactivate: true)
        waitUntilFront(target, itemID: item.id, host: host, action: action, arguments: arguments, attemptsLeft: Self.frontWaitAttempts)
    }

    private func close(reactivate: Bool) {
        panel?.orderOut(nil)
        fieldsOf = nil
        if reactivate { remembered?.activate(options: []) }
    }

    /// 기억한 앱이 다시 앞에 오기를 짧게 기다린 뒤 대조한다. 끝내 다르면 아무것도 입력하지 않는다.
    private func waitUntilFront(_ target: NSRunningApplication, itemID: UUID, host: HostName?,
                                action: String, arguments: [String], attemptsLeft: Int) {
        let current = NSWorkspace.shared.frontmostApplication
        if current?.processIdentifier != target.processIdentifier, attemptsLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.frontWaitInterval) {
                self.waitUntilFront(target, itemID: itemID, host: host, action: action, arguments: arguments,
                                    attemptsLeft: attemptsLeft - 1)
            }
            return
        }
        let allowed = FrontAppGuard.allowsTyping(remembered: Self.identity(target),
                                                 current: current.map(Self.identity),
                                                 own: Self.identity(NSRunningApplication.current))
        guard allowed else {
            AppLog.result("type", host: host, code: "front-app-changed")
            return
        }
        typeItem(itemID, host: host, action: action, arguments: arguments)
    }

    /// 값은 타이핑 직전에 금고에서 다시 읽는다. 선택 창이 떠 있는 사이 바뀐 값을 쓰지 않는다.
    /// 사람이 고른 입력이라 위임은 보지 않는다. 포트가 등록표 · 실행 파일 고정을 보고 타이핑 어댑터로 넘긴다.
    private func typeItem(_ itemID: UUID, host: HostName?, action: String, arguments: [String]) {
        let plan: DeliveryPlan
        let fields: [ResolvedField]
        do {
            let contents = try vault.load()
            guard let item = contents.item(id: itemID), item.deletedAt == nil else {
                AppLog.result("type", host: host, code: "not-found")
                return
            }
            plan = try port.plan(DeliveryRequest(item: item, adapter: .typing, action: action, arguments: arguments),
                                 registry: contents.adapterRegistry)
            // 타이핑하지 않는 칸의 값이 없어도 막지 않는다. 타이핑할 칸이 없으면 어댑터가 거부한다.
            fields = item.fields.compactMap { try? contents.resolved($0) }
        } catch let rejection as AdapterRejection {
            AppLog.result("type", host: host, code: Self.logCode(rejection))
            return
        } catch {
            AppLog.result("type", host: host, code: LogCode(error: error))
            return
        }
        port.deliver(plan, context: DeliveryContext(fields: fields), tunnel: nil, output: { _, _ in }) { result in
            switch result {
            case .success(let outcome):
                AppLog.result("type", host: host, code: LogCode(KeyTyper.Outcome(exitCode: outcome.exitCode)))
            case .failure(let rejection):
                AppLog.result("type", host: host, code: Self.logCode(rejection))
            }
        }
    }

    private static func logCode(_ rejection: AdapterRejection) -> LogCode {
        if case .needsReconfirmation = rejection { return "needs-reconfirmation" }
        return "not-found"
    }

    private static func identity(_ app: NSRunningApplication) -> AppIdentity {
        AppIdentity(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
    }

    private static let frontWaitAttempts = 20
    private static let frontWaitInterval: TimeInterval = 0.05
}

/// 앱을 활성화하지 않고도 키 입력을 받는 패널. 런처형 선택 창(Spotlight 류)의 표준 구성이다 (#1421).
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
