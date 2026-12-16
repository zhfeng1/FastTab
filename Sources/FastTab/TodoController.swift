import AppKit

/// Double-tap trigger → todo panel.
/// - Type text + Enter: add a todo bound to the context that was frontmost when the panel opened.
/// - Empty field + Enter / click: jump back to the selected todo's tab / conversation / window.
/// - The list is ordered by last visit, and the todo you're currently "in" is skipped for the initial
///   selection, so double-tap + Enter flips between the two most recent todos.
final class TodoController {
    let store: TodoStore
    private let navigator: TodoNavigator
    private let hud = TodoHUD()

    var onOpenSettings: (() -> Void)?
    var onPendingCountChanged: ((Int) -> Void)?
    var trigger: SwitchTrigger = .doubleControl

    private var displayed: [TodoItem] = []
    private var capturedAnchor: TodoAnchor?
    private var captureToken = 0
    private var waitingForCapture = false
    private var pendingSubmit: String?
    private var editingID: UUID?
    private var showingArchive = false
    private var activeSelection: UUID?
    private var archiveTimer: Timer?
    private var userMovedSelection = false
    private var previousApp: NSRunningApplication?

    var isVisible: Bool { hud.isVisible }

    init(windowTracker: WindowTracker, tabProviderManager: TabProviderManager, store: TodoStore = TodoStore()) {
        self.store = store
        navigator = TodoNavigator(windowTracker: windowTracker, tabProviderManager: tabProviderManager)

        store.onChange = { [weak self] in
            guard let self else { return }
            self.onPendingCountChanged?(self.store.pendingCount)
        }

        hud.onSubmit = { [weak self] text in self?.handleSubmit(text) }
        hud.onCancel = { [weak self] in self?.cancel() }
        hud.onActivateIndex = { [weak self] idx in self?.jump(toIndex: idx) }
        hud.onToggleDoneIndex = { [weak self] idx in self?.toggleDone(index: idx) }
        hud.onToggleArchive = { [weak self] in self?.toggle() }
        hud.onEditIndex = { [weak self] idx in self?.beginEdit(index: idx) }
        hud.onBindCodexLink = { [weak self] idx in self?.bindCodexLink(index: idx) }
        hud.onOpenSettings = { [weak self] in
            self?.hideAndRestore(restoreFocus: false)
            self?.onOpenSettings?()
        }
        hud.onSelectionMoved = { [weak self] in
            self?.userMovedSelection = true
        }
    }

    func diagnoseClaude(app: NSRunningApplication) -> String {
        navigator.diagnoseClaude(app: app)
    }

    // MARK: - Show / Hide

    func toggle() {
        guard hud.isVisible else {
            show()
            return
        }
        guard editingID == nil else { return }
        pendingSubmit = nil
        if !showingArchive { activeSelection = selectedID }
        showingArchive.toggle()
        refresh(keepSelectionOn: showingArchive ? nil : activeSelection)
    }

    func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        capturedAnchor = nil
        waitingForCapture = true
        pendingSubmit = nil
        editingID = nil
        userMovedSelection = false
        showingArchive = false
        loadList()
        hud.show(items: displayed, trigger: trigger)

        captureToken += 1
        let token = captureToken
        navigator.captureCurrentContext(of: previousApp) { [weak self] anchor in
            guard let self, self.captureToken == token, self.hud.isVisible else { return }
            self.waitingForCapture = false
            self.capturedAnchor = anchor
            self.hud.setContext(anchor?.displayText ?? "（当前应用不支持定位，仅记录文字）")
            if let anchor, self.editingID == nil, self.pendingSubmit == nil {
                self.hud.prefillTitle(anchor.suggestedTitle)
            }
            self.applyInitialSelection()
            if let text = self.pendingSubmit {
                self.pendingSubmit = nil
                if self.editingID == nil, self.hud.inputText == text { self.handleSubmit(text) }
            }
        }
    }

    /// Hides without doing anything else (e.g. another HUD is opening).
    func dismiss() {
        guard hud.isVisible else { return }
        hideAndRestore(restoreFocus: false)
    }

    private func cancel() {
        if editingID != nil {
            editingID = nil
            hud.endEditing()
            return
        }
        hideAndRestore(restoreFocus: true)
    }

    private func hideAndRestore(restoreFocus: Bool) {
        captureToken += 1
        archiveTimer?.invalidate()
        archiveTimer = nil
        pendingSubmit = nil
        editingID = nil
        hud.hide()
        if restoreFocus, let app = previousApp, !app.isTerminated {
            app.activate(options: [])
        }
        previousApp = nil
    }

    /// If the most recently visited todo is where we already are, preselect the next one (Alt-Tab style).
    private func applyInitialSelection() {
        guard !userMovedSelection, hud.selectedIndex == 0, let here = capturedAnchor, displayed.count >= 2,
              let first = displayed.first, !first.isDone,
              let anchor = first.anchor, anchor.isSameContext(as: here),
              !displayed[1].isDone else {
            return
        }
        hud.updateSelection(index: 1)
    }

    // MARK: - Actions

    private func handleSubmit(_ text: String) {
        if let id = editingID {
            if !text.isEmpty {
                store.update(id) { $0.text = text }
            }
            editingID = nil
            hud.endEditing()
            refresh(keepSelectionOn: id)
            return
        }

        if showingArchive {
            jump(toIndex: hud.selectedIndex)
            return
        }

        if waitingForCapture {
            pendingSubmit = text
            return
        }

        if !text.isEmpty {
            let (item, result) = store.add(text: text, anchor: capturedAnchor)
            hud.endEditing()
            refresh(keepSelectionOn: item.id)
            switch result {
            case .existing:
                hud.showStatus("已选中已有待办，未重复添加。")
            case .restored:
                hud.showStatus("已恢复原待办，保留原有标题。")
            case .added:
                if capturedAnchor?.codexTitle != nil, capturedAnchor?.codexThreadID == nil {
                    hud.showCodexBindingHint()
                }
            }
            return
        }

        jump(toIndex: hud.selectedIndex)
    }

    private func jump(toIndex idx: Int) {
        guard idx >= 0, idx < displayed.count else { return }
        let item = displayed[idx]
        if item.anchor?.codexTitle != nil, item.anchor?.codexThreadID == nil {
            hud.updateSelection(index: idx)
            hud.showCodexBindingHint()
            return
        }
        store.update(item.id) { $0.lastVisitedAt = Date() }
        hideAndRestore(restoreFocus: false)
        if let anchor = item.anchor {
            navigator.jump(to: anchor)
        }
    }

    private func bindCodexLink(index: Int) {
        guard displayed.indices.contains(index),
              displayed[index].anchor?.bundleIdentifier == CodexThreadIndex.bundleIdentifier else {
            NSSound.beep()
            return
        }
        guard let link = NSPasteboard.general.string(forType: .string),
              let threadID = CodexThreadIndex.threadID(from: link) else {
            hud.showCodexBindingHint()
            return
        }
        let id = displayed[index].id
        guard !store.items.contains(where: { $0.id != id && $0.anchor?.codexThreadID == threadID }) else {
            hud.showStatus("该会话已关联其他待办，未重复绑定。")
            return
        }
        store.update(id) { $0.anchor?.codexThreadID = threadID }
        refresh(keepSelectionOn: id)
        hud.setContext(capturedAnchor?.displayText)
    }

    private func toggleDone(index idx: Int) {
        guard idx >= 0, idx < displayed.count else { return }
        let id = displayed[idx].id
        store.update(id) { item in
            item.setDone(!item.isDone)
            if !item.isDone { item.lastVisitedAt = Date() }
        }
        showingArchive = false
        refresh(keepSelectionOn: id)
    }

    private func beginEdit(index idx: Int) {
        guard idx >= 0, idx < displayed.count else { return }
        editingID = displayed[idx].id
        hud.beginEditing(text: displayed[idx].text)
    }

    private var selectedID: UUID? {
        displayed.indices.contains(hud.selectedIndex) ? displayed[hud.selectedIndex].id : nil
    }

    private func loadList() {
        archiveTimer?.invalidate()
        let now = Date()
        displayed = store.list(archived: showingArchive, at: now)
        guard let next = store.items.compactMap(\.archiveAt).filter({ $0 > now }).min() else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            guard let self, self.hud.isVisible else { return }
            self.refresh(keepSelectionOn: self.selectedID, fallback: self.hud.selectedIndex)
        }
        archiveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refresh(keepSelectionOn id: UUID?, fallback: Int = 0) {
        loadList()
        userMovedSelection = true
        let index = displayed.firstIndex { $0.id == id } ?? fallback
        hud.reload(items: displayed, selectedIndex: index, archived: showingArchive)
    }
}
