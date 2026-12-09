import AppKit

/// Floating AppKit HUD for double-tap Quick App Launcher (press A-Z / 0-9 to open or focus bound apps).
final class QuickLaunchHUD {
    var onSelectBinding: ((QuickLaunchBinding) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onClickOutside: (() -> Void)?

    private let panel: NSPanel
    private let rootContentView = NSView()
    private let headerBadge = NSTextField(labelWithString: "快速启动")
    private let headerCountLabel = NSTextField(labelWithString: "")
    private let headerHintLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let gridContainer = QuickLaunchFlippedView()
    private let emptyContainer = NSView()
    private let emptyTitleLabel = NSTextField(labelWithString: "尚未配置应用快捷键")
    private let emptyButton = NSButton(title: "打开设置配置 (⌘,)", target: nil, action: nil)

    private var tileViews: [QuickLaunchTileView] = []
    private var hoveredIndex: Int?
    private var lastMouseLocation: NSPoint = .zero
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var globalMouseMoveMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var flashResetWorkItem: DispatchWorkItem?
    private var iconCache: [String: NSImage] = [:]

    private let defaultHintText = "按 A-Z / 0-9 打开 · ⌘, 配置 · Esc 取消"
    private let headerHeight: CGFloat = 40
    private let tileWidth: CGFloat = 196
    private let tileHeight: CGFloat = 46
    private let tileGapX: CGFloat = 8
    private let tileGapY: CGFloat = 6
    private let contentPaddingX: CGFloat = 12
    private let contentPaddingTop: CGFloat = 8
    private let contentPaddingBottom: CGFloat = 12
    private let maxVisibleRows: Int = 9

    var isVisible: Bool {
        panel.isVisible
    }

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 180),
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

        let bounds = NSRect(x: 0, y: 0, width: 440, height: 180)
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

        headerBadge.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        headerBadge.textColor = .labelColor
        headerBadge.translatesAutoresizingMaskIntoConstraints = false

        headerCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        headerCountLabel.textColor = .secondaryLabelColor
        headerCountLabel.translatesAutoresizingMaskIntoConstraints = false

        headerHintLabel.stringValue = defaultHintText
        headerHintLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        headerHintLabel.textColor = .tertiaryLabelColor
        headerHintLabel.alignment = .right
        headerHintLabel.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        headerView.addSubview(headerBadge)
        headerView.addSubview(headerCountLabel)
        headerView.addSubview(headerHintLabel)
        rootContentView.addSubview(divider)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.documentView = gridContainer
        rootContentView.addSubview(scrollView)

        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.isHidden = true
        rootContentView.addSubview(emptyContainer)

        emptyTitleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        emptyTitleLabel.textColor = .secondaryLabelColor
        emptyTitleLabel.alignment = .center
        emptyTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(emptyTitleLabel)

        emptyButton.bezelStyle = .rounded
        emptyButton.target = self
        emptyButton.action = #selector(handleEmptySettingsClick)
        emptyButton.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(emptyButton)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: rootContentView.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: headerHeight),

            headerBadge.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 18),
            headerBadge.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerCountLabel.leadingAnchor.constraint(equalTo: headerBadge.trailingAnchor, constant: 8),
            headerCountLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerHintLabel.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -18),
            headerHintLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            headerHintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: headerCountLabel.trailingAnchor, constant: 12),

            divider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor, constant: 14),
            divider.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor, constant: -14),
            divider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: rootContentView.bottomAnchor),

            emptyContainer.topAnchor.constraint(equalTo: divider.bottomAnchor),
            emptyContainer.leadingAnchor.constraint(equalTo: rootContentView.leadingAnchor),
            emptyContainer.trailingAnchor.constraint(equalTo: rootContentView.trailingAnchor),
            emptyContainer.bottomAnchor.constraint(equalTo: rootContentView.bottomAnchor),

            emptyTitleLabel.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            emptyTitleLabel.centerYAnchor.constraint(equalTo: emptyContainer.centerYAnchor, constant: -16),

            emptyButton.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            emptyButton.topAnchor.constraint(equalTo: emptyTitleLabel.bottomAnchor, constant: 12)
        ])
    }

    func show(bindings: [QuickLaunchBinding], runningBundleIDs: Set<String>) {
        flashResetWorkItem?.cancel()
        flashResetWorkItem = nil
        headerHintLabel.stringValue = defaultHintText
        headerHintLabel.textColor = .tertiaryLabelColor
        hoveredIndex = nil
        lastMouseLocation = NSEvent.mouseLocation

        let sorted = bindings.sorted { QuickLaunchKey.sortOrder($0.key) < QuickLaunchKey.sortOrder($1.key) }
        headerCountLabel.stringValue = "\(sorted.count) 个应用"

        if sorted.isEmpty {
            scrollView.isHidden = true
            emptyContainer.isHidden = false
            clearTiles()
            resizeAndCenter(width: 440, height: headerHeight + 1 + 116)
        } else {
            emptyContainer.isHidden = true
            scrollView.isHidden = false
            let columns: Int
            if sorted.count <= 4 {
                columns = 2
            } else if sorted.count <= 14 {
                columns = 2
            } else {
                columns = 3
            }
            let effectiveCols = sorted.count == 1 ? 1 : columns
            let panelWidth = max(440, contentPaddingX * 2 + CGFloat(effectiveCols) * tileWidth + CGFloat(max(0, effectiveCols - 1)) * tileGapX)
            let totalRows = Int(ceil(Double(sorted.count) / Double(effectiveCols)))
            let visibleRows = min(totalRows, maxVisibleRows)
            let visibleGridHeight = contentPaddingTop + CGFloat(visibleRows) * tileHeight + CGFloat(max(0, visibleRows - 1)) * tileGapY + contentPaddingBottom
            let totalHeight = headerHeight + 1 + visibleGridHeight

            rebuildTiles(bindings: sorted, columns: effectiveCols, panelWidth: panelWidth, runningBundleIDs: runningBundleIDs)
            resizeAndCenter(width: panelWidth, height: totalHeight)
        }

        panel.orderFrontRegardless()
        installEventMonitors()
    }

    func flashUnboundKey(_ key: String) {
        flashResetWorkItem?.cancel()
        headerHintLabel.stringValue = "按键 \(key) 未绑定应用 · ⌘, 配置 · Esc 取消"
        headerHintLabel.textColor = .systemOrange

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.headerHintLabel.stringValue = self.defaultHintText
            self.headerHintLabel.textColor = .tertiaryLabelColor
        }
        flashResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    func hide() {
        flashResetWorkItem?.cancel()
        flashResetWorkItem = nil
        removeEventMonitors()
        setHovered(index: nil)
        panel.orderOut(nil)
    }

    @objc private func handleEmptySettingsClick() {
        onOpenSettings?()
    }

    // MARK: - Grid & Icons

    private func clearTiles() {
        for v in tileViews {
            v.removeFromSuperview()
        }
        tileViews.removeAll(keepingCapacity: true)
    }

    private func rebuildTiles(
        bindings: [QuickLaunchBinding],
        columns: Int,
        panelWidth: CGFloat,
        runningBundleIDs: Set<String>
    ) {
        clearTiles()

        let actualTileWidth = (panelWidth - contentPaddingX * 2 - CGFloat(max(0, columns - 1)) * tileGapX) / CGFloat(columns)
        let totalRows = Int(ceil(Double(bindings.count) / Double(columns)))
        let totalHeight = contentPaddingTop + CGFloat(totalRows) * tileHeight + CGFloat(max(0, totalRows - 1)) * tileGapY + contentPaddingBottom
        gridContainer.frame = NSRect(x: 0, y: 0, width: panelWidth, height: totalHeight)

        for (idx, binding) in bindings.enumerated() {
            let row = idx / columns
            let col = idx % columns
            let x = contentPaddingX + CGFloat(col) * (actualTileWidth + tileGapX)
            let y = contentPaddingTop + CGFloat(row) * (tileHeight + tileGapY)

            let tile = QuickLaunchTileView(frame: NSRect(x: x, y: y, width: actualTileWidth, height: tileHeight))
            let icon = resolveIcon(for: binding)
            let isRunning = !binding.bundleIdentifier.isEmpty && runningBundleIDs.contains(binding.bundleIdentifier)
            tile.configure(binding: binding, icon: icon, isRunning: isRunning)
            tile.onClick = { [weak self] in
                self?.onSelectBinding?(binding)
            }
            gridContainer.addSubview(tile)
            tileViews.append(tile)
        }
    }

    private func resolveIcon(for binding: QuickLaunchBinding) -> NSImage? {
        let cacheKey = !binding.appPath.isEmpty ? binding.appPath : binding.bundleIdentifier
        if let cached = iconCache[cacheKey] {
            return cached
        }
        var resolvedPath: String?
        if !binding.appPath.isEmpty, FileManager.default.fileExists(atPath: binding.appPath) {
            resolvedPath = binding.appPath
        } else if !binding.bundleIdentifier.isEmpty,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: binding.bundleIdentifier) {
            resolvedPath = url.path
        }
        let icon = resolvedPath.map { NSWorkspace.shared.icon(forFile: $0) }
            ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)
        if let icon {
            iconCache[cacheKey] = icon
        }
        return icon
    }

    private func resizeAndCenter(width: CGFloat, height: CGFloat) {
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let clampedHeight = min(height, screenFrame.height * 0.78)
        let originX = screenFrame.midX - width / 2
        let originY = screenFrame.midY - clampedHeight / 2 + 24
        panel.setFrame(NSRect(x: originX, y: originY, width: width, height: clampedHeight), display: true)
    }

    // MARK: - Mouse Hover & Click Outside Monitors

    private func setHovered(index: Int?) {
        let validIndex = index.flatMap { ($0 >= 0 && $0 < tileViews.count) ? $0 : nil }
        if hoveredIndex == validIndex { return }
        if let prev = hoveredIndex, prev >= 0 && prev < tileViews.count {
            tileViews[prev].setHovered(false)
        }
        hoveredIndex = validIndex
        if let next = validIndex {
            tileViews[next].setHovered(true)
        }
    }

    private func handleMouseMoved() {
        guard panel.isVisible, !tileViews.isEmpty else { return }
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
        let gridPt = gridContainer.convert(winPt, from: nil)
        if let idx = tileViews.firstIndex(where: { $0.frame.contains(gridPt) }) {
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
                self?.handleMouseMoved()
            }
        }
        if localMouseMoveMonitor == nil {
            localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
                self?.handleMouseMoved()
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
}

private final class QuickLaunchFlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class QuickLaunchTileView: NSView {
    var onClick: (() -> Void)?

    private let keyCapView = NSView()
    private let keyLabel = NSTextField(labelWithString: "")
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let runningDot = NSView()
    private var isHoveredTile: Bool = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        setupSubviews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceColors()
    }

    private func setupSubviews() {
        keyCapView.wantsLayer = true
        keyCapView.layer?.cornerRadius = 7
        keyCapView.layer?.borderWidth = 1
        keyCapView.frame = NSRect(x: 8, y: 10, width: 26, height: 26)
        addSubview(keyCapView)

        keyLabel.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .bold)
        keyLabel.textColor = .labelColor
        keyLabel.alignment = .center
        keyLabel.frame = NSRect(x: 0, y: 4, width: 26, height: 18)
        keyCapView.addSubview(keyLabel)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.frame = NSRect(x: 42, y: 9, width: 28, height: 28)
        addSubview(iconView)

        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.frame = NSRect(x: 78, y: 14, width: max(40, bounds.width - 98), height: 18)
        addSubview(nameLabel)

        runningDot.wantsLayer = true
        runningDot.layer?.cornerRadius = 3
        runningDot.frame = NSRect(x: bounds.width - 14, y: 20, width: 6, height: 6)
        runningDot.isHidden = true
        addSubview(runningDot)

        refreshAppearanceColors()
    }

    func configure(binding: QuickLaunchBinding, icon: NSImage?, isRunning: Bool) {
        keyLabel.stringValue = binding.key.uppercased()
        iconView.image = icon
        nameLabel.stringValue = binding.appName
        runningDot.isHidden = !isRunning
        setHovered(false)
    }

    func setHovered(_ hovered: Bool) {
        isHoveredTile = hovered
        refreshAppearanceColors()
    }

    private func refreshAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            keyCapView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            keyCapView.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
            runningDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            if isHoveredTile {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
                layer?.borderWidth = 1
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
            } else {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}
