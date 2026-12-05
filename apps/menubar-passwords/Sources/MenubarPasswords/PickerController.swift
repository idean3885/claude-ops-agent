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
        NSApp.activate(ignoringOtherApps: true)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 280),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "항목 선택 (Return: 암호 · Shift-Return: 아이디+암호 · Esc: 닫기)"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        searchField.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("host"))
        column.width = 320
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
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
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
            let withUsername = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            choose(withUsername: withUsername)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close(reactivate: true)
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
            return true
        default:
            return false
        }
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

    private func choose(withUsername: Bool) {
        let row = table.selectedRow
        guard row >= 0, row < shownHosts.count else { return }
        let host = shownHosts[row]
        guard let target = remembered else {
            AppLog.result("type", host: host, code: "no-front-app")
            close(reactivate: false)
            return
        }
        close(reactivate: true)
        waitUntilFront(target, host: host, withUsername: withUsername, attemptsLeft: Self.frontWaitAttempts)
    }

    private func close(reactivate: Bool) {
        panel?.orderOut(nil)
        if reactivate { remembered?.activate(options: []) }
    }

    /// 기억한 앱이 다시 앞에 오기를 짧게 기다린 뒤 대조한다. 끝내 다르면 아무것도 입력하지 않는다.
    private func waitUntilFront(_ target: NSRunningApplication, host: HostName, withUsername: Bool, attemptsLeft: Int) {
        let current = NSWorkspace.shared.frontmostApplication
        if current?.processIdentifier != target.processIdentifier, attemptsLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.frontWaitInterval) {
                self.waitUntilFront(target, host: host, withUsername: withUsername, attemptsLeft: attemptsLeft - 1)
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
        typeEntry(for: host, withUsername: withUsername)
    }

    private func typeEntry(for host: HostName, withUsername: Bool) {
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
        let segments: [KeyTyper.Segment] = withUsername
            ? [.text(entry.username), .tab, .text(entry.password)]
            : [.text(entry.password)]
        let outcome = KeyTyper.type(segments)
        AppLog.result("type", host: host, code: LogCode(outcome))
    }

    private static func identity(_ app: NSRunningApplication) -> AppIdentity {
        AppIdentity(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
    }

    private static let frontWaitAttempts = 20
    private static let frontWaitInterval: TimeInterval = 0.05
}
