import AppKit
import Carbon

/// Floating todo panel: a text field on top (type + Enter = add) and the todo list below (Enter on empty field = jump back).
/// The panel is non-activating but can become key, so typing works without stealing activation from the current app.
final class TodoHUD: NSObject, NSTextFieldDelegate {
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onActivateIndex: ((Int) -> Void)?
    var onToggleDoneIndex: ((Int) -> Void)?
    var onToggleArchive: (() -> Void)?
    var onEditIndex: ((Int) -> Void)?
    var onBindCodexLink: ((Int) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onSelectionMoved: (() -> Void)?

    private let panel: TodoKeyPanel
    private let rootContentView = NSView()
    private let headerBadge = NSTextField(labelWithString: "待办")
    private let headerCountLabel = NSTextField(labelWithString: "")
    private let headerHintLabel = NSTextField(labelWithString: "")
    private let archiveButton = NSButton(title: "", target: nil, action: nil)
    private let divider = NSBox()
    private lazy var dividerTop = divider.topAnchor.constraint(equalTo: rootContentView.topAnchor)
    private let contextLabel = NSTextField(labelWithString: "")
    private let inputField = NSTextField(string: "")
    private let scrollView = NSScrollView()
    private let listContainer = TodoFlippedView()
    private let emptyLabel = NSTextField(labelWithString: "")

    private var rows: [TodoRowView] = []
    private(set) var selectedIndex: Int = 0
    private var globalClickMonitor: Any?
    private var showingArchive = false
    private var archiveShortcut = ""
    private var isEditingExisting = false
    private var isAutoFilled = false
    private var hasUserEditedInput = false
    private var isUpdatingInputProgrammatically = false

    private let panelWidth: CGFloat = 600
    private let headerHeight: CGFloat = 38
    private let inputAreaHeight: CGFloat = 70
    private let rowHeight: CGFloat = 48
    private let maxVisibleRows = 8
    private let listPadding: CGFloat = 8

    private let defaultHint = "Enter 新增/跳转 · 悬停或 ↑↓ 选择 · ⌘D 完成 · ⌘E 编辑"
    private let defaultPlaceholder = "输入新待办，按 Enter 记录（清空后按 Enter 跳转选中项）"

    var isVisible: Bool { panel.isVisible }

    var inputText: String {
        inputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    override init() {
        panel = TodoKeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.acceptsMouseMovedEvents = true
        panel.onMouseMoved = { [weak self] location in
            self?.selectRow(under: location)
        }
        panel.onCommandKey = { [weak self] event in
            self?.handleCommandKey(event) ?? false
        }
        panel.onArchiveKey = { [weak self] event in
            self?.handleArchiveKey(event) ?? false
        }

        panel.installHUDContent(rootContentView)
        setupLayout()
    }

    private func setupLayout() {
        for v in [headerBadge, headerCountLabel, headerHintLabel, archiveButton, contextLabel, inputField, scrollView, emptyLabel, divider] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            rootContentView.addSubview(v)
        }

        headerBadge.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        headerBadge.textColor = .labelColor

        headerCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        headerCountLabel.textColor = .secondaryLabelColor

        headerHintLabel.stringValue = defaultHint
        headerHintLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        headerHintLabel.textColor = .tertiaryLabelColor
        headerHintLabel.alignment = .right
        headerHintLabel.lineBreakMode = .byTruncatingHead

        archiveButton.target = self
        archiveButton.action = #selector(toggleArchive)
        archiveButton.bezelStyle = .inline
        archiveButton.controlSize = .small
        archiveButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        contextLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        contextLabel.textColor = .secondaryLabelColor
        contextLabel.lineBreakMode = .byTruncatingTail

        inputField.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        inputField.placeholderString = defaultPlaceholder
        inputField.isBezeled = true
        inputField.bezelStyle = .roundedBezel
        inputField.focusRingType = .none
        inputField.delegate = self
        inputField.cell?.usesSingleLineMode = true
        inputField.cell?.wraps = false
        inputField.cell?.isScrollable = true

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.documentView = listContainer
        NotificationCenter.default.addObserver(
            self, selector: #selector(listDidScroll(_:)), name: NSScrollView.didLiveScrollNotification, object: scrollView
        )

        emptyLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.alignment = .center

        divider.boxType = .separator

        NSLayoutConstraint.activate([
            headerBadge.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor, constant: 18),
            headerBadge.centerYAnchor.constraint(equalTo: rootContentView.topAnchor, constant: headerHeight / 2),

            headerCountLabel.leadingAnchor.constraint(equalTo: headerBadge.trailingAnchor, constant: 8),
            headerCountLabel.centerYAnchor.constraint(equalTo: headerBadge.centerYAnchor),

            archiveButton.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor, constant: -16),
            archiveButton.centerYAnchor.constraint(equalTo: headerBadge.centerYAnchor),
            headerHintLabel.trailingAnchor.constraint(equalTo: archiveButton.leadingAnchor, constant: -10),
            headerHintLabel.centerYAnchor.constraint(equalTo: headerBadge.centerYAnchor),
            headerHintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: headerCountLabel.trailingAnchor, constant: 12),

            inputField.topAnchor.constraint(equalTo: rootContentView.topAnchor, constant: headerHeight),
            inputField.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor, constant: 16),
            inputField.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor, constant: -16),
            inputField.heightAnchor.constraint(equalToConstant: 28),

            contextLabel.topAnchor.constraint(equalTo: inputField.bottomAnchor, constant: 6),
            contextLabel.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor, constant: 20),
            contextLabel.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor, constant: -20),

            dividerTop,
            divider.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor, constant: 14),
            divider.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor, constant: -14),
            divider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: rootContentView.bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor)
        ])
    }

    // MARK: - Public API

    func show(items: [TodoItem], trigger: SwitchTrigger) {
        archiveShortcut = trigger == .disabled ? "" : "  \(trigger.displayName)"
        isEditingExisting = false
        isAutoFilled = false
        hasUserEditedInput = false
        setInputString("", selectAll: false)
        inputField.placeholderString = defaultPlaceholder
        setContext(nil)
        reload(items: items, selectedIndex: 0, archived: false)

        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.makeFirstResponder(inputField)
        installClickMonitor()
    }

    /// Prefills the input field with a suggested title if the user hasn't started typing or editing yet.
    /// Selects all text so pressing Enter immediately records it, typing replaces it, and arrow keys refine it.
    func prefillTitle(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !isEditingExisting,
              !hasUserEditedInput,
              inputField.stringValue.isEmpty else {
            return
        }
        if let textView = inputField.currentEditor() as? NSTextView, textView.hasMarkedText() {
            return
        }
        setInputString(trimmed, selectAll: !showingArchive)
        isAutoFilled = true
    }

    func hide() {
        removeClickMonitor()
        panel.orderOut(nil)
    }

    func setContext(_ text: String?) {
        if let text, !text.isEmpty {
            contextLabel.stringValue = "📎 新待办将绑定：\(text)"
        } else {
            contextLabel.stringValue = "📎 正在识别当前页签/对话…"
        }
    }

    func showCodexBindingHint() {
        showStatus("请在目标 Codex 会话按 ⌘⌥L 复制链接，再选中这条待办按 ⌘L 绑定。")
    }

    func showStatus(_ text: String) {
        if showingArchive {
            headerHintLabel.stringValue = text
        } else {
            contextLabel.stringValue = text
        }
    }

    @objc private func toggleArchive() {
        onToggleArchive?()
    }

    func reload(items: [TodoItem], selectedIndex: Int, archived: Bool) {
        if showingArchive != archived {
            showingArchive = archived
            if archived { panel.makeFirstResponder(nil) }
            inputField.isHidden = archived
            contextLabel.isHidden = archived
            if !archived, panel.isVisible {
                panel.makeFirstResponder(inputField)
                if isAutoFilled { inputField.selectText(nil) }
            }
        }
        let topHeight = headerHeight + (archived ? 0 : inputAreaHeight)
        dividerTop.constant = topHeight
        headerBadge.stringValue = archived ? "已归档" : "待办"
        headerHintLabel.stringValue = archived ? "Enter 打开 · ↑↓ 选择 · ⌘D 恢复 · Esc 关闭" : defaultHint
        archiveButton.title = (archived ? "返回待办" : "查看归档") + archiveShortcut
        archiveButton.isEnabled = !isEditingExisting
        emptyLabel.stringValue = archived ? "暂无归档 · 完成的待办会在 10 分钟后归档" : "还没有待办 · 确认或输入标题后按 Enter 新增"
        for r in rows { r.removeFromSuperview() }
        rows.removeAll()

        let pending = items.filter { !$0.isDone }.count
        headerCountLabel.stringValue = archived ? "\(items.count) 项" : "\(pending) 项未完成"

        let contentHeight = listPadding * 2 + CGFloat(items.count) * rowHeight
        listContainer.frame = NSRect(x: 0, y: 0, width: panelWidth, height: max(contentHeight, 1))

        for (idx, item) in items.enumerated() {
            let row = TodoRowView(frame: NSRect(x: 10, y: listPadding + CGFloat(idx) * rowHeight, width: panelWidth - 20, height: rowHeight - 4))
            row.configure(item: item, archived: archived)
            row.onClick = { [weak self] in
                self?.onActivateIndex?(idx)
            }
            listContainer.addSubview(row)
            rows.append(row)
        }

        emptyLabel.isHidden = !items.isEmpty
        let visibleRows = max(1, min(items.count, maxVisibleRows))
        let listHeight = listPadding * 2 + CGFloat(visibleRows) * rowHeight
        resizeAndCenter(height: topHeight + 1 + listHeight)
        updateSelection(index: selectedIndex)
    }

    func updateSelection(index: Int, scrollToVisible: Bool = true) {
        guard !rows.isEmpty else {
            selectedIndex = 0
            return
        }
        if rows.indices.contains(selectedIndex) {
            rows[selectedIndex].setSelected(false)
        }
        selectedIndex = max(0, min(index, rows.count - 1))
        rows[selectedIndex].setSelected(true)
        if scrollToVisible {
            listContainer.scrollToVisible(rows[selectedIndex].frame.insetBy(dx: 0, dy: -listPadding))
        }
    }

    func beginEditing(text: String) {
        isEditingExisting = true
        archiveButton.isEnabled = false
        isAutoFilled = false
        hasUserEditedInput = true
        setInputString(text, selectAll: false)
        inputField.placeholderString = "编辑待办 · Enter 保存 · Esc 放弃"
        panel.makeFirstResponder(inputField)
        inputField.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    func endEditing() {
        isEditingExisting = false
        archiveButton.isEnabled = true
        isAutoFilled = false
        hasUserEditedInput = false
        setInputString("", selectAll: false)
        inputField.placeholderString = defaultPlaceholder
    }

    private func setInputString(_ text: String, selectAll: Bool) {
        isUpdatingInputProgrammatically = true
        inputField.stringValue = text
        if let editor = inputField.currentEditor() {
            if editor.string != text {
                editor.string = text
            }
            if selectAll {
                editor.selectedRange = NSRange(location: 0, length: (text as NSString).length)
            }
        } else if selectAll {
            panel.makeFirstResponder(inputField)
            inputField.selectText(nil)
        }
        isUpdatingInputProgrammatically = false
    }

    var isEditing: Bool { isEditingExisting }

    // MARK: - Keyboard

    func controlTextDidChange(_ obj: Notification) {
        guard !isUpdatingInputProgrammatically else { return }
        hasUserEditedInput = true
        isAutoFilled = false
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            onSubmit?(inputText)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
            moveSelection(by: -1)
            return true
        default:
            return false
        }
    }

    private func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        if !showingArchive && !isEditingExisting {
            hasUserEditedInput = true
            if isAutoFilled {
                setInputString("", selectAll: false)
                isAutoFilled = false
            }
        }
        moveSelection(to: (selectedIndex + delta + rows.count) % rows.count, scrollToVisible: true)
    }

    @objc private func listDidScroll(_ notification: Notification) {
        selectRow(under: panel.mouseLocationOutsideOfEventStream)
    }

    private func selectRow(under location: NSPoint) {
        guard panel.isVisible, !isEditingExisting else { return }
        let point = listContainer.convert(location, from: nil)
        let index = Int((point.y - listPadding) / rowHeight)
        guard listContainer.visibleRect.contains(point), rows.indices.contains(index),
              rows[index].frame.contains(point) else { return }
        moveSelection(to: index, scrollToVisible: false)
    }

    private func moveSelection(to index: Int, scrollToVisible: Bool) {
        if selectedIndex != index {
            updateSelection(index: index, scrollToVisible: scrollToVisible)
        }
        onSelectionMoved?()
    }

    private func handleArchiveKey(_ event: NSEvent) -> Bool {
        guard showingArchive, event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: onActivateIndex?(selectedIndex)
        case kVK_Escape: onCancel?()
        case kVK_DownArrow: moveSelection(by: 1)
        case kVK_UpArrow: moveSelection(by: -1)
        case kVK_Tab: moveSelection(by: event.modifierFlags.contains(.shift) ? -1 : 1)
        default: return false
        }
        return true
    }

    /// ⌘-shortcuts; returns true when handled.
    private func handleCommandKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods.contains(.command), !mods.contains(.control), !mods.contains(.option) else { return false }

        // Let text editing shortcuts (copy/paste/select all/undo) work in the field
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch key {
        case "d":
            guard !rows.isEmpty, !isEditingExisting, !event.isARepeat else { return true }
            onToggleDoneIndex?(selectedIndex)
            return true
        case "e":
            guard !rows.isEmpty, !isEditingExisting, !showingArchive else { return true }
            onEditIndex?(selectedIndex)
            return true
        case "l":
            guard !rows.isEmpty, !isEditingExisting else { return true }
            onBindCodexLink?(selectedIndex)
            return true
        case ",":
            onOpenSettings?()
            return true
        // A menu-bar-only app has no Edit menu, so standard text shortcuts must be routed by hand
        case "a":
            return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
        case "c":
            return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case "v":
            return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case "x":
            return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case "z":
            let undo = mods.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))
            return NSApp.sendAction(undo, to: nil, from: self)
        default:
            return false
        }
    }

    // MARK: - Layout & Monitors

    private func resizeAndCenter(height: CGFloat) {
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let clampedHeight = min(height, screenFrame.height * 0.8)
        let originX = screenFrame.midX - panelWidth / 2
        // Anchor the top edge so the input field doesn't jump when the list grows/shrinks
        let topY = screenFrame.midY + screenFrame.height * 0.22
        panel.setFrame(NSRect(x: originX, y: topY - clampedHeight, width: panelWidth, height: clampedHeight), display: true)
    }

    private func installClickMonitor() {
        guard globalClickMonitor == nil else { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            if !self.panel.frame.contains(NSEvent.mouseLocation) {
                self.onCancel?()
            }
        }
    }

    private func removeClickMonitor() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
    }
}

/// Borderless panels refuse key status by default; the todo panel needs it for text input.
private final class TodoKeyPanel: NSPanel {
    var onCommandKey: ((NSEvent) -> Bool)?
    var onArchiveKey: ((NSEvent) -> Bool)?
    var onMouseMoved: ((NSPoint) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onArchiveKey?(event) == true { return }
        if event.type == .mouseMoved {
            onMouseMoved?(event.locationInWindow)
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onCommandKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

private final class TodoFlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class TodoRowView: NSView {
    var onClick: (() -> Void)?

    private let statusLabel = NSTextField(labelWithString: "")
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var isSelectedRow = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10

        statusLabel.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        statusLabel.frame = NSRect(x: 10, y: 12, width: 20, height: 20)
        addSubview(statusLabel)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.frame = NSRect(x: 34, y: 10, width: 24, height: 24)
        addSubview(iconView)

        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 66, y: 4, width: frameRect.width - 76, height: 19)
        addSubview(titleLabel)

        subtitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.frame = NSRect(x: 66, y: 24, width: frameRect.width - 76, height: 16)
        addSubview(subtitleLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    func configure(item: TodoItem, archived: Bool) {
        statusLabel.stringValue = item.isDone ? "✓" : "○"
        statusLabel.textColor = item.isDone ? .systemGreen : .secondaryLabelColor
        titleLabel.stringValue = item.text
        titleLabel.textColor = item.isDone && !archived ? .secondaryLabelColor : .labelColor

        var subtitle = item.anchor?.displayText ?? "未绑定位置"
        if !archived, let deadline = item.archiveAt {
            subtitle = "\(deadline.formatted(date: .omitted, time: .shortened)) 归档 · ⌘D 撤销 · \(subtitle)"
        } else {
            let date = item.completedAt ?? item.createdAt
            subtitle += " · " + TodoRowView.relativeFormatter.localizedString(for: date, relativeTo: Date())
        }
        subtitleLabel.stringValue = subtitle

        if let bid = item.anchor?.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            iconView.image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            iconView.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)
        }
        iconView.alphaValue = item.isDone && !archived ? 0.45 : 1
        refreshColors()
    }

    func setSelected(_ selected: Bool) {
        isSelectedRow = selected
        refreshColors()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSelectedRow {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
                layer?.borderWidth = 1
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()
}
