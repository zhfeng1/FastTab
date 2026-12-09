import AppKit

/// Pure AppKit TabTab-style floating HUD (App Icon + Title + Subtitle, <2ms render).
final class SwitcherHUD {
    var onCommitIndex: ((Int) -> Void)?
    var onClickOutside: (() -> Void)?

    private let panel: NSPanel
    private let rootContentView = NSView()
    private let headerModeBadge = NSTextField(labelWithString: "")
    private let headerCountLabel = NSTextField(labelWithString: "")
    private let headerHintLabel = NSTextField(labelWithString: "Tab 切换 · W 关闭 · ⌘, 设置 · Esc 取消")
    private let scrollView = NSScrollView()
    private let listContainer = FlippedStackView()

    private var rowViews: [HUDRowView] = []
    private var selectedIndex: Int = 0
    private var hoveredIndex: Int?
    private var lastMouseLocation: NSPoint = .zero
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var globalMouseMoveMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var scrollObserver: NSObjectProtocol?

    private let panelWidth: CGFloat = 560
    private let rowHeight: CGFloat = 52
    private let headerHeight: CGFloat = 40
    private let maxVisibleRows: Int = 9
    private let verticalPadding: CGFloat = 10

    var isVisible: Bool {
        panel.isVisible
    }

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.isMovable = false

        let bounds = NSRect(x: 0, y: 0, width: panelWidth, height: 200)
        rootContentView.frame = bounds
        rootContentView.autoresizingMask = [.width, .height]

        if #available(macOS 26.0, *) {
            let glassView = NSGlassEffectView(frame: bounds)
            glassView.autoresizingMask = [.width, .height]
            glassView.style = .regular
            glassView.cornerRadius = 22
            glassView.contentView = rootContentView
            panel.contentView = glassView
        } else {
            let effectView = NSVisualEffectView(frame: bounds)
            effectView.autoresizingMask = [.width, .height]
            effectView.material = .hudWindow
            effectView.blendingMode = .behindWindow
            effectView.state = .active
            effectView.wantsLayer = true
            effectView.layer?.cornerRadius = 18
            effectView.layer?.masksToBounds = true
            effectView.layer?.borderWidth = 1
            effectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
            effectView.addSubview(rootContentView)
            panel.contentView = effectView
        }

        setupLayout()
    }

    private func setupLayout() {
        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false
        rootContentView.addSubview(headerView)

        headerModeBadge.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        headerModeBadge.textColor = NSColor.labelColor
        headerModeBadge.translatesAutoresizingMaskIntoConstraints = false

        headerCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        headerCountLabel.textColor = NSColor.secondaryLabelColor
        headerCountLabel.translatesAutoresizingMaskIntoConstraints = false

        headerHintLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        headerHintLabel.textColor = NSColor.tertiaryLabelColor
        headerHintLabel.alignment = .right
        headerHintLabel.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        headerView.addSubview(headerModeBadge)
        headerView.addSubview(headerCountLabel)
        headerView.addSubview(headerHintLabel)
        rootContentView.addSubview(divider)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder

        listContainer.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = listContainer
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            self.lastMouseLocation = NSEvent.mouseLocation
            self.setHovered(index: nil)
        }
        rootContentView.addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: rootContentView.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: headerHeight),

            headerModeBadge.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 18),
            headerModeBadge.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerCountLabel.leadingAnchor.constraint(equalTo: headerModeBadge.trailingAnchor, constant: 8),
            headerCountLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerHintLabel.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -18),
            headerHintLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            headerHintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: headerCountLabel.trailingAnchor, constant: 12),

            divider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor, constant: 14),
            divider.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor, constant: -14),
            divider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: rootContentView.bottomAnchor, constant: -verticalPadding)
        ])
    }

    func show(mode: SwitcherMode, items: [SwitcherItem], selectedIndex: Int) {
        self.selectedIndex = max(0, min(selectedIndex, max(0, items.count - 1)))
        self.hoveredIndex = nil
        self.lastMouseLocation = NSEvent.mouseLocation
        headerModeBadge.stringValue = mode.badgeText
        headerCountLabel.stringValue = "\(items.count) 项"

        rebuildRows(items: items)
        resizeAndCenter(itemCount: items.count)
        updateSelectionVisuals(scrollToVisible: true)

        panel.orderFrontRegardless()
        installEventMonitors()
    }

    func updateSelection(index: Int) {
        guard !rowViews.isEmpty else { return }
        let clamped = max(0, min(index, rowViews.count - 1))
        lastMouseLocation = NSEvent.mouseLocation
        setHovered(index: nil)
        if clamped == selectedIndex { return }
        rowViews[selectedIndex].setSelected(false)
        selectedIndex = clamped
        rowViews[selectedIndex].setSelected(true)
        scrollRowToVisible(selectedIndex)
    }

    func hide() {
        removeEventMonitors()
        setHovered(index: nil)
        panel.orderOut(nil)
    }

    private func setHovered(index: Int?) {
        let validIndex = index.flatMap { ($0 >= 0 && $0 < rowViews.count) ? $0 : nil }
        if hoveredIndex == validIndex { return }
        if let prev = hoveredIndex, prev >= 0 && prev < rowViews.count {
            rowViews[prev].setHovered(false)
        }
        hoveredIndex = validIndex
        if let next = validIndex {
            rowViews[next].setHovered(true)
        }
    }

    private func handleRealMouseMoved() {
        guard panel.isVisible else { return }
        let loc = NSEvent.mouseLocation
        guard abs(loc.x - lastMouseLocation.x) >= 1.5 || abs(loc.y - lastMouseLocation.y) >= 1.5 else {
            return
        }
        lastMouseLocation = loc

        guard panel.frame.contains(loc) else {
            setHovered(index: nil)
            return
        }
        let winPt = panel.convertPoint(fromScreen: loc)
        let scrollPt = scrollView.convert(winPt, from: nil)
        guard scrollView.bounds.contains(scrollPt) else {
            setHovered(index: nil)
            return
        }
        let listPt = listContainer.convert(winPt, from: nil)
        let idx = Int(floor(listPt.y / rowHeight))
        if idx >= 0 && idx < rowViews.count {
            setHovered(index: idx)
        } else {
            setHovered(index: nil)
        }
    }

    private func installEventMonitors() {
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                guard let self, self.panel.isVisible else { return }
                if !self.panel.frame.contains(NSEvent.mouseLocation) {
                    self.onClickOutside?()
                }
            }
        }
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, self.panel.isVisible else { return event }
                if !self.panel.frame.contains(NSEvent.mouseLocation) {
                    self.onClickOutside?()
                }
                return event
            }
        }
        if globalMouseMoveMonitor == nil {
            globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
                self?.handleRealMouseMoved()
            }
        }
        if localMouseMoveMonitor == nil {
            localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
                self?.handleRealMouseMoved()
                return event
            }
        }
    }

    private func removeEventMonitors() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
        if let m = localClickMonitor {
            NSEvent.removeMonitor(m)
            localClickMonitor = nil
        }
        if let m = globalMouseMoveMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMoveMonitor = nil
        }
        if let m = localMouseMoveMonitor {
            NSEvent.removeMonitor(m)
            localMouseMoveMonitor = nil
        }
    }

    // MARK: - Internal Layout

    private func rebuildRows(items: [SwitcherItem]) {
        for v in rowViews {
            v.removeFromSuperview()
        }
        rowViews.removeAll(keepingCapacity: true)

        let totalHeight = CGFloat(items.count) * rowHeight
        listContainer.frame = NSRect(x: 0, y: 0, width: panelWidth, height: max(rowHeight, totalHeight))

        for (idx, item) in items.enumerated() {
            let row = HUDRowView(frame: NSRect(
                x: 8,
                y: CGFloat(idx) * rowHeight,
                width: panelWidth - 16,
                height: rowHeight - 2
            ))
            row.configure(item: item, isSelected: idx == selectedIndex)
            row.onClick = { [weak self] in
                self?.onCommitIndex?(idx)
            }
            listContainer.addSubview(row)
            rowViews.append(row)
        }
    }

    private func updateSelectionVisuals(scrollToVisible: Bool) {
        for (idx, row) in rowViews.enumerated() {
            row.setSelected(idx == selectedIndex)
        }
        if scrollToVisible {
            scrollRowToVisible(selectedIndex)
        }
    }

    private func scrollRowToVisible(_ index: Int) {
        guard index >= 0 && index < rowViews.count else { return }
        let rowFrame = rowViews[index].frame.insetBy(dx: 0, dy: -6)
        listContainer.scrollToVisible(rowFrame)
    }

    private func resizeAndCenter(itemCount: Int) {
        let visibleCount = max(1, min(itemCount, maxVisibleRows))
        let listHeight = CGFloat(visibleCount) * rowHeight
        let totalHeight = headerHeight + 5 + listHeight + verticalPadding

        // Position centered on the screen containing the mouse cursor
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let originX = screenFrame.midX - panelWidth / 2
        let originY = screenFrame.midY - totalHeight / 2 + 24
        panel.setFrame(NSRect(x: originX, y: originY, width: panelWidth, height: totalHeight), display: true)
    }
}

// MARK: - Flipped Document View

private final class FlippedStackView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - TabTab-Style Compact Row View (Icon + Title + Subtitle + Badge)

private final class HUDRowView: NSView {
    var onClick: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let activeDot = NSView()
    private var isSelectedRow: Bool = false
    private var isHoveredRow: Bool = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 13
        setupSubviews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupSubviews() {
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.frame = NSRect(x: 12, y: 9, width: 32, height: 32)
        addSubview(iconView)

        activeDot.wantsLayer = true
        activeDot.layer?.cornerRadius = 3
        activeDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        activeDot.frame = NSRect(x: 4, y: 22, width: 6, height: 6)
        activeDot.isHidden = true
        addSubview(activeDot)

        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.frame = NSRect(x: 54, y: 7, width: bounds.width - 126, height: 19)
        addSubview(titleLabel)

        subtitleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.frame = NSRect(x: 54, y: 27, width: bounds.width - 126, height: 16)
        addSubview(subtitleLabel)

        badgeLabel.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
        badgeLabel.textColor = .secondaryLabelColor
        badgeLabel.alignment = .right
        badgeLabel.lineBreakMode = .byTruncatingTail
        badgeLabel.frame = NSRect(x: bounds.width - 68, y: 17, width: 56, height: 16)
        addSubview(badgeLabel)
    }

    func configure(item: SwitcherItem, isSelected: Bool) {
        iconView.image = item.icon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        iconView.alphaValue = item.isMinimized ? 0.55 : 1.0

        titleLabel.stringValue = item.title
        let trimmedSub = item.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSub.isEmpty {
            subtitleLabel.stringValue = item.isMinimized ? "已最小化" : ""
            subtitleLabel.isHidden = !item.isMinimized
            titleLabel.frame.origin.y = item.isMinimized ? 7 : 15
        } else {
            subtitleLabel.stringValue = item.isMinimized ? "\(trimmedSub) · 已最小化" : trimmedSub
            subtitleLabel.isHidden = false
            titleLabel.frame.origin.y = 7
        }
        activeDot.isHidden = !item.isCurrent

        if let badge = item.badge, !badge.isEmpty {
            badgeLabel.stringValue = badge
            badgeLabel.isHidden = false
        } else if item.isCurrent {
            badgeLabel.stringValue = "当前"
            badgeLabel.isHidden = false
        } else {
            badgeLabel.isHidden = true
        }

        setSelected(isSelected)
    }

    func setSelected(_ selected: Bool) {
        isSelectedRow = selected
        refreshVisualStyle()
    }

    func setHovered(_ hovered: Bool) {
        isHoveredRow = hovered
        refreshVisualStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshVisualStyle()
    }

    private func refreshVisualStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            activeDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            if isSelectedRow {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor
                layer?.borderWidth = 1
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
                titleLabel.textColor = .labelColor
                subtitleLabel.textColor = NSColor.labelColor.withAlphaComponent(0.75)
            } else if isHoveredRow {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
                titleLabel.textColor = .labelColor
                subtitleLabel.textColor = .secondaryLabelColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
                titleLabel.textColor = .labelColor
                subtitleLabel.textColor = .secondaryLabelColor
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}
