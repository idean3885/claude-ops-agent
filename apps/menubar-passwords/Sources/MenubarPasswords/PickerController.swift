import AppKit
import PasswordsCore

/// 단축키 선택기. 단축키 시점의 앞 앱을 기억하고, 고른 항목을 그 앱이 그대로 앞일 때만 타이핑한다.
final class PickerController: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let store: CredentialStore
    private var panel: NSPanel?
    private let searchField = NSSearchField()
    private let table = NSTableView()
    private var allHosts: [HostName] = []
    private var shownHosts: [HostName] = []
    private var remembered: NSRunningApplication?

    init(store: CredentialStore) {
        self.store = store
        super.init()
    }

    func open() {
        remembered = NSWorkspace.shared.frontmostApplication
        do {
            allHosts = try store.list()
        } catch {
            AppLog.result("list", host: nil, code: LogCode(error: error))
            allHosts = []
        }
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
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 280),
                             styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "아이디 · 암호 입력"
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        searchField.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("host"))
        column.width = 320
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        // 클릭해도 키 입력은 검색 칸에 남겨 Enter · ↑ ↓ 가 그대로 동작하게 한다. 더블클릭은 입력이다.
        table.refusesFirstResponder = true
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        let stack = NSStackView(views: [searchField, scroll])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        panel.contentView = stack
        return panel
    }

    private func applyFilter() {
        let query = searchField.stringValue.lowercased()
        shownHosts = query.isEmpty ? allHosts : allHosts.filter { $0.value.contains(query) }
        table.reloadData()
        if !shownHosts.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    func controlTextDidChange(_ obj: Notification) { applyFilter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch PickerFlow.action(for: NSStringFromSelector(selector)) {
        case .typeLogin:
            choose()
        case .close:
            close(reactivate: true)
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
        guard !shownHosts.isEmpty else { return }
        let next = min(max(table.selectedRow + delta, 0), shownHosts.count - 1)
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shownHosts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: shownHosts[row].value)
    }

    private func choose() {
        let row = table.selectedRow
        guard row >= 0, row < shownHosts.count else { return }
        let host = shownHosts[row]
        guard let target = remembered else {
            AppLog.result("type", host: host, code: "no-front-app")
            close(reactivate: false)
            return
        }
        close(reactivate: true)
        waitUntilFront(target, host: host, attemptsLeft: Self.frontWaitAttempts)
    }

    private func close(reactivate: Bool) {
        panel?.orderOut(nil)
        if reactivate { remembered?.activate(options: []) }
    }

    /// 기억한 앱이 다시 앞에 오기를 짧게 기다린 뒤 대조한다. 끝내 다르면 아무것도 입력하지 않는다.
    private func waitUntilFront(_ target: NSRunningApplication, host: HostName, attemptsLeft: Int) {
        let current = NSWorkspace.shared.frontmostApplication
        if current?.processIdentifier != target.processIdentifier, attemptsLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.frontWaitInterval) {
                self.waitUntilFront(target, host: host, attemptsLeft: attemptsLeft - 1)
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
        typeEntry(for: host)
    }

    private func typeEntry(for host: HostName) {
        let entry: CredentialEntry
        do {
            guard let found = try store.get(host: host) else {
                AppLog.result("type", host: host, code: "not-found")
                return
            }
            entry = found
        } catch {
            AppLog.result("type", host: host, code: LogCode(error: error))
            return
        }
        let segments: [KeyTyper.Segment] = PickerFlow.loginSteps(entry).map {
            switch $0 {
            case .text(let value): return .text(value)
            case .tab: return .tab
            }
        }
        let outcome = KeyTyper.type(segments)
        AppLog.result("type", host: host, code: LogCode(outcome))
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
