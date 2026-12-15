import AppKit
import ApplicationServices
import UniformTypeIdentifiers

enum SettingsTab: Int {
    case general = 0
    case quickLaunch = 1
}

struct FastTabSettings {
    var windowTrigger: SwitchTrigger
    var tabTrigger: SwitchTrigger
    var launcherTrigger: SwitchTrigger
    var todoTrigger: SwitchTrigger = .disabled
    var quickLaunchBindings: [QuickLaunchBinding]
    var mergeSameAppWindowTabs: Bool
    var fastSwitchDelayMs: Int

    /// When `selected` was taken from another action, hand that action the previous trigger (double-tap-only actions get .disabled otherwise).
    private mutating func resolveConflicts(selected: SwitchTrigger, previous: SwitchTrigger, owner: SwitchActionKind) {
        guard selected != .disabled else { return }
        if owner != .windows, windowTrigger == selected {
            windowTrigger = previous
        }
        if owner != .tabs, tabTrigger == selected {
            tabTrigger = previous
        }
        if owner != .launcher, launcherTrigger == selected {
            launcherTrigger = (previous.isDoubleTap || previous == .disabled) ? previous : .disabled
        }
        if owner != .todo, todoTrigger == selected {
            todoTrigger = (previous.isDoubleTap || previous == .disabled) ? previous : .disabled
        }
    }

    mutating func setWindowTrigger(_ selected: SwitchTrigger) {
        let previous = windowTrigger
        windowTrigger = selected
        resolveConflicts(selected: selected, previous: previous, owner: .windows)
    }

    mutating func setTabTrigger(_ selected: SwitchTrigger) {
        let previous = tabTrigger
        tabTrigger = selected
        resolveConflicts(selected: selected, previous: previous, owner: .tabs)
    }

    mutating func setLauncherTrigger(_ selected: SwitchTrigger) {
        let validSelected = (selected == .disabled || selected.isDoubleTap) ? selected : .disabled
        let previous = launcherTrigger
        launcherTrigger = validSelected
        resolveConflicts(selected: validSelected, previous: previous, owner: .launcher)
    }

    mutating func setTodoTrigger(_ selected: SwitchTrigger) {
        let validSelected = (selected == .disabled || selected.isDoubleTap) ? selected : .disabled
        let previous = todoTrigger
        todoTrigger = validSelected
        resolveConflicts(selected: validSelected, previous: previous, owner: .todo)
    }
}

private struct DiscoveredApp {
    let appName: String
    let bundleIdentifier: String
    let appPath: String
}

final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    var onSettingsChanged: ((FastTabSettings) -> Void)?
    var onOpenAccessibility: (() -> Void)?
    var onRunDiagnosis: (() -> Void)?
    var onOpenLog: (() -> Void)?
    var onQuit: (() -> Void)?

    private var settings: FastTabSettings
    private var discoveredApps: [DiscoveredApp] = []

    private let tabControl = NSSegmentedControl(labels: ["常规与触发", "快速启动映射"], trackingMode: .selectOne, target: nil, action: nil)
    private let generalTabView = NSView()
    private let launcherTabView = NSView()

    // General tab controls
    private let statusDot = DynamicDotView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let authButton = NSButton(title: "打开系统设置", target: nil, action: nil)

    private let windowTriggerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let tabTriggerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let launcherTriggerGeneralPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let mergeTabsCheckbox = NSButton(checkboxWithTitle: "跨窗口合并同应用页签（同时列出该应用所有窗口的页签）", target: nil, action: nil)

    private let delaySlider = NSSlider(value: 150, minValue: 0, maxValue: 400, target: nil, action: nil)
    private let delayValueLabel = NSTextField(labelWithString: "150 ms")

    // Quick Launch tab controls
    private let launcherTriggerDetailPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let keyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let appPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let bindingsTableView = KeyHandlingTableView()
    private let bindingCountLabel = NSTextField(labelWithString: "")
    private let changeAppButton = NSButton(title: "更换应用...", target: nil, action: nil)
    private let removeBindingButton = NSButton(title: "删除", target: nil, action: nil)

    private let allTriggerChoices = SwitchTrigger.allChoices
    private let doubleTapChoices = SwitchTrigger.doubleTapChoices

    init(settings: FastTabSettings) {
        self.settings = settings
        self.settings.quickLaunchBindings.sort { QuickLaunchKey.sortOrder($0.key) < QuickLaunchKey.sortOrder($1.key) }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 504),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "FastTab 设置"
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        reloadInstalledApps()
        setupUI()
        applySettingsToControls()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(settings: FastTabSettings) {
        var normalized = settings
        normalized.quickLaunchBindings.sort { QuickLaunchKey.sortOrder($0.key) < QuickLaunchKey.sortOrder($1.key) }
        self.settings = normalized
        applySettingsToControls()
    }

    func updatePermissionStatus(trusted: Bool, running: Bool) {
        if trusted && running {
            statusDot.fillColor = .systemGreen
            statusLabel.stringValue = "辅助功能已授权 · 快捷键监听运行中"
            authButton.isHidden = true
        } else if trusted && !running {
            statusDot.fillColor = .systemOrange
            statusLabel.stringValue = "已授权但事件监听未启动"
            authButton.title = "重试启动"
            authButton.isHidden = false
        } else {
            statusDot.fillColor = .systemRed
            statusLabel.stringValue = "需要授予「辅助功能」权限才能拦截快捷键"
            authButton.title = "打开辅助功能设置"
            authButton.isHidden = false
        }
    }

    func showAndFocus(tab: SettingsTab? = nil) {
        if let tab {
            selectTab(tab)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func selectTab(_ tab: SettingsTab) {
        tabControl.selectedSegment = tab.rawValue
        updateVisibleTab()
    }

    // MARK: - Layout

    private func setupUI() {
        guard let content = window?.contentView else { return }

        // Top segmented tab switcher
        tabControl.segmentStyle = .automatic
        tabControl.selectedSegment = SettingsTab.general.rawValue
        tabControl.target = self
        tabControl.action = #selector(handleTabChanged)
        tabControl.frame = NSRect(x: 130, y: 460, width: 260, height: 28)
        content.addSubview(tabControl)

        let tabContentFrame = NSRect(x: 0, y: 66, width: 520, height: 384)
        generalTabView.frame = tabContentFrame
        launcherTabView.frame = tabContentFrame
        content.addSubview(generalTabView)
        content.addSubview(launcherTabView)

        setupGeneralTab()
        setupLauncherTab()
        updateVisibleTab()

        // Shared bottom utility bar
        let bottomDivider = NSBox(frame: NSRect(x: 20, y: 62, width: 480, height: 1))
        bottomDivider.boxType = .separator
        content.addSubview(bottomDivider)

        let diagBtn = NSButton(title: "3 秒后诊断页签", target: self, action: #selector(handleDiagClick))
        diagBtn.bezelStyle = .rounded
        diagBtn.frame = NSRect(x: 20, y: 18, width: 128, height: 32)
        content.addSubview(diagBtn)

        let logBtn = NSButton(title: "查看性能日志", target: self, action: #selector(handleLogClick))
        logBtn.bezelStyle = .rounded
        logBtn.frame = NSRect(x: 156, y: 18, width: 112, height: 32)
        content.addSubview(logBtn)

        let quitBtn = NSButton(title: "退出 FastTab", target: self, action: #selector(handleQuitClick))
        quitBtn.bezelStyle = .rounded
        quitBtn.frame = NSRect(x: 396, y: 18, width: 104, height: 32)
        content.addSubview(quitBtn)
    }

    private func setupGeneralTab() {
        // 1. Permission card
        let permBox = makeCard(frame: NSRect(x: 20, y: 306, width: 480, height: 64))
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 5
        statusDot.frame = NSRect(x: 16, y: 27, width: 10, height: 10)
        permBox.addSubview(statusDot)

        statusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        statusLabel.frame = NSRect(x: 34, y: 22, width: 295, height: 19)
        permBox.addSubview(statusLabel)

        authButton.bezelStyle = .rounded
        authButton.target = self
        authButton.action = #selector(handleAuthClick)
        authButton.frame = NSRect(x: 336, y: 16, width: 130, height: 30)
        permBox.addSubview(authButton)
        generalTabView.addSubview(permBox)

        // 2. Hotkey & Behavior card
        let mainBox = makeCard(frame: NSRect(x: 20, y: 16, width: 480, height: 276))

        let sectionTitle = NSTextField(labelWithString: "触发方式与响应设置")
        sectionTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        sectionTitle.frame = NSRect(x: 16, y: 244, width: 240, height: 20)
        mainBox.addSubview(sectionTitle)

        let windowLabel = NSTextField(labelWithString: "切换 App / 跨桌面窗口：")
        windowLabel.font = .systemFont(ofSize: 12.5)
        windowLabel.frame = NSRect(x: 16, y: 210, width: 230, height: 20)
        mainBox.addSubview(windowLabel)

        configureTriggerPopup(windowTriggerPopup, choices: allTriggerChoices, action: #selector(handleWindowTriggerChanged))
        windowTriggerPopup.frame = NSRect(x: 294, y: 206, width: 170, height: 26)
        mainBox.addSubview(windowTriggerPopup)

        let tabLabel = NSTextField(labelWithString: "切换页签 / 同应用窗口：")
        tabLabel.font = .systemFont(ofSize: 12.5)
        tabLabel.frame = NSRect(x: 16, y: 176, width: 230, height: 20)
        mainBox.addSubview(tabLabel)

        configureTriggerPopup(tabTriggerPopup, choices: allTriggerChoices, action: #selector(handleTabTriggerChanged))
        tabTriggerPopup.frame = NSRect(x: 294, y: 172, width: 170, height: 26)
        mainBox.addSubview(tabTriggerPopup)

        let launcherLabel = NSTextField(labelWithString: "快速启动应用（仅双击）：")
        launcherLabel.font = .systemFont(ofSize: 12.5)
        launcherLabel.frame = NSRect(x: 16, y: 142, width: 230, height: 20)
        mainBox.addSubview(launcherLabel)

        configureTriggerPopup(launcherTriggerGeneralPopup, choices: doubleTapChoices, action: #selector(handleLauncherTriggerChanged(_:)))
        launcherTriggerGeneralPopup.frame = NSRect(x: 294, y: 138, width: 170, height: 26)
        mainBox.addSubview(launcherTriggerGeneralPopup)

        mergeTabsCheckbox.font = .systemFont(ofSize: 12)
        mergeTabsCheckbox.target = self
        mergeTabsCheckbox.action = #selector(handleMergeTabsToggled)
        mergeTabsCheckbox.frame = NSRect(x: 16, y: 108, width: 448, height: 20)
        mainBox.addSubview(mergeTabsCheckbox)

        let sep = NSBox(frame: NSRect(x: 16, y: 94, width: 448, height: 1))
        sep.boxType = .separator
        mainBox.addSubview(sep)

        let delayLabel = NSTextField(labelWithString: "极速盲切延迟（仅按住模式）：")
        delayLabel.font = .systemFont(ofSize: 12.5)
        delayLabel.frame = NSRect(x: 16, y: 66, width: 230, height: 18)
        mainBox.addSubview(delayLabel)

        delayValueLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        delayValueLabel.alignment = .right
        delayValueLabel.frame = NSRect(x: 344, y: 66, width: 120, height: 18)
        mainBox.addSubview(delayValueLabel)

        delaySlider.target = self
        delaySlider.action = #selector(handleSliderChanged)
        delaySlider.isContinuous = true
        delaySlider.numberOfTickMarks = 9
        delaySlider.allowsTickMarkValuesOnly = false
        delaySlider.frame = NSRect(x: 16, y: 38, width: 448, height: 22)
        mainBox.addSubview(delaySlider)

        let tipLabel = NSTextField(labelWithString: "提示：快速启动触发后按 A-Z / 0-9 打开应用 · 详细映射请在「快速启动映射」页签配置")
        tipLabel.font = .systemFont(ofSize: 11)
        tipLabel.textColor = .secondaryLabelColor
        tipLabel.frame = NSRect(x: 16, y: 12, width: 450, height: 16)
        mainBox.addSubview(tipLabel)

        generalTabView.addSubview(mainBox)
    }

    private func setupLauncherTab() {
        // 1. Trigger card (double-tap only)
        let triggerCard = makeCard(frame: NSRect(x: 20, y: 320, width: 480, height: 50))

        let triggerLabel = NSTextField(labelWithString: "触发方式（仅支持双击）：")
        triggerLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        triggerLabel.frame = NSRect(x: 14, y: 15, width: 175, height: 20)
        triggerCard.addSubview(triggerLabel)

        configureTriggerPopup(launcherTriggerDetailPopup, choices: doubleTapChoices, action: #selector(handleLauncherTriggerChanged(_:)))
        launcherTriggerDetailPopup.frame = NSRect(x: 188, y: 12, width: 126, height: 26)
        triggerCard.addSubview(launcherTriggerDetailPopup)

        let triggerHint = NSTextField(labelWithString: "触发后按 A-Z / 0-9 打开")
        triggerHint.font = .systemFont(ofSize: 11)
        triggerHint.textColor = .secondaryLabelColor
        triggerHint.alignment = .right
        triggerHint.frame = NSRect(x: 320, y: 16, width: 146, height: 16)
        triggerCard.addSubview(triggerHint)

        launcherTabView.addSubview(triggerCard)

        // 2. Add / Bind bar card
        let addCard = makeCard(frame: NSRect(x: 20, y: 234, width: 480, height: 76))

        let keyLabel = NSTextField(labelWithString: "按键：")
        keyLabel.font = .systemFont(ofSize: 12)
        keyLabel.frame = NSRect(x: 14, y: 44, width: 42, height: 18)
        addCard.addSubview(keyLabel)

        keyPopup.frame = NSRect(x: 54, y: 40, width: 140, height: 26)
        addCard.addSubview(keyPopup)

        let appLabel = NSTextField(labelWithString: "应用：")
        appLabel.font = .systemFont(ofSize: 12)
        appLabel.frame = NSRect(x: 204, y: 44, width: 42, height: 18)
        addCard.addSubview(appLabel)

        appPopup.frame = NSRect(x: 244, y: 40, width: 222, height: 26)
        addCard.addSubview(appPopup)

        let bindBtn = NSButton(title: "绑定 / 更新", target: self, action: #selector(handleBindSelectedApp))
        bindBtn.bezelStyle = .rounded
        bindBtn.keyEquivalent = "\r"
        bindBtn.frame = NSRect(x: 14, y: 8, width: 96, height: 26)
        addCard.addSubview(bindBtn)

        let browseBtn = NSButton(title: "从访达选择应用...", target: self, action: #selector(handleBrowseAndBindApp))
        browseBtn.bezelStyle = .rounded
        browseBtn.frame = NSRect(x: 118, y: 8, width: 132, height: 26)
        addCard.addSubview(browseBtn)

        let refreshAppsBtn = NSButton(title: "刷新应用列表", target: self, action: #selector(handleRefreshApps))
        refreshAppsBtn.bezelStyle = .rounded
        refreshAppsBtn.frame = NSRect(x: 364, y: 8, width: 102, height: 26)
        addCard.addSubview(refreshAppsBtn)

        launcherTabView.addSubview(addCard)

        // 3. Bindings table card
        let tableCard = makeCard(frame: NSRect(x: 20, y: 12, width: 480, height: 212))

        let scrollView = NSScrollView(frame: NSRect(x: 8, y: 38, width: 464, height: 166))
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder

        let keyCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("key"))
        keyCol.title = "按键"
        keyCol.width = 56
        keyCol.minWidth = 48
        keyCol.maxWidth = 70

        let appCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
        appCol.title = "应用"
        appCol.width = 186
        appCol.minWidth = 120

        let pathCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathCol.title = "路径"
        pathCol.width = 200
        pathCol.minWidth = 120

        bindingsTableView.addTableColumn(keyCol)
        bindingsTableView.addTableColumn(appCol)
        bindingsTableView.addTableColumn(pathCol)
        bindingsTableView.rowHeight = 28
        bindingsTableView.usesAlternatingRowBackgroundColors = true
        bindingsTableView.allowsMultipleSelection = false
        bindingsTableView.dataSource = self
        bindingsTableView.delegate = self
        bindingsTableView.target = self
        bindingsTableView.doubleAction = #selector(handleTableDoubleClick)
        bindingsTableView.onDeleteKeyPressed = { [weak self] in
            self?.handleRemoveSelectedBinding()
        }

        scrollView.documentView = bindingsTableView
        tableCard.addSubview(scrollView)

        bindingCountLabel.font = .systemFont(ofSize: 11.5)
        bindingCountLabel.textColor = .secondaryLabelColor
        bindingCountLabel.frame = NSRect(x: 12, y: 10, width: 210, height: 18)
        tableCard.addSubview(bindingCountLabel)

        changeAppButton.bezelStyle = .rounded
        changeAppButton.target = self
        changeAppButton.action = #selector(handleChangeSelectedRowApp)
        changeAppButton.frame = NSRect(x: 288, y: 6, width: 104, height: 26)
        tableCard.addSubview(changeAppButton)

        removeBindingButton.bezelStyle = .rounded
        removeBindingButton.target = self
        removeBindingButton.action = #selector(handleRemoveSelectedBinding)
        removeBindingButton.frame = NSRect(x: 398, y: 6, width: 74, height: 26)
        tableCard.addSubview(removeBindingButton)

        launcherTabView.addSubview(tableCard)

        populateAppPopup()
    }

    private func makeCard(frame: NSRect) -> NSView {
        DynamicCardView(frame: frame)
    }

    private func configureTriggerPopup(_ popup: NSPopUpButton, choices: [SwitchTrigger], action: Selector) {
        popup.removeAllItems()
        for choice in choices {
            popup.addItem(withTitle: choice.displayName)
            popup.lastItem?.representedObject = choice.rawValue
        }
        popup.target = self
        popup.action = action
    }

    private func updateVisibleTab() {
        let isGeneral = tabControl.selectedSegment == SettingsTab.general.rawValue
        generalTabView.isHidden = !isGeneral
        launcherTabView.isHidden = isGeneral
    }

    private func applySettingsToControls() {
        if let winIdx = allTriggerChoices.firstIndex(of: settings.windowTrigger) {
            windowTriggerPopup.selectItem(at: winIdx)
        }
        if let tabIdx = allTriggerChoices.firstIndex(of: settings.tabTrigger) {
            tabTriggerPopup.selectItem(at: tabIdx)
        }
        if let launcherIdx = doubleTapChoices.firstIndex(of: settings.launcherTrigger) {
            launcherTriggerGeneralPopup.selectItem(at: launcherIdx)
            launcherTriggerDetailPopup.selectItem(at: launcherIdx)
        }
        mergeTabsCheckbox.state = settings.mergeSameAppWindowTabs ? .on : .off
        delaySlider.integerValue = settings.fastSwitchDelayMs
        delayValueLabel.stringValue = settings.fastSwitchDelayMs == 0 ? "0 ms（立即显示）" : "\(settings.fastSwitchDelayMs) ms"

        refreshKeyPopupTitles()
        bindingsTableView.reloadData()
        updateBindingTableFooter()
    }

    private func refreshKeyPopupTitles() {
        let previouslySelectedKey = selectedKeyFromPopup() ?? QuickLaunchKey.allKeys.first ?? "A"
        let bindingByKey = Dictionary(uniqueKeysWithValues: settings.quickLaunchBindings.map { ($0.key.uppercased(), $0) })

        keyPopup.removeAllItems()
        for key in QuickLaunchKey.allKeys {
            let title: String
            if let existing = bindingByKey[key] {
                title = "\(key)  ·  \(existing.appName)"
            } else {
                title = key
            }
            keyPopup.addItem(withTitle: title)
            keyPopup.lastItem?.representedObject = key
        }

        if let idx = QuickLaunchKey.allKeys.firstIndex(of: previouslySelectedKey) {
            keyPopup.selectItem(at: idx)
        }
    }

    private func selectedKeyFromPopup() -> String? {
        keyPopup.selectedItem?.representedObject as? String
    }

    private func updateBindingTableFooter() {
        bindingCountLabel.stringValue = "已配置 \(settings.quickLaunchBindings.count) / \(QuickLaunchKey.allKeys.count) 个按键"
        let hasSelection = bindingsTableView.selectedRow >= 0 && bindingsTableView.selectedRow < settings.quickLaunchBindings.count
        changeAppButton.isEnabled = hasSelection
        removeBindingButton.isEnabled = hasSelection
    }

    // MARK: - Installed App Discovery

    private func reloadInstalledApps() {
        var byPath: [String: DiscoveredApp] = [:]
        let fm = FileManager.default
        let searchDirs = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications")
        ]

        func registerApp(at url: URL) {
            guard url.pathExtension.lowercased() == "app" else { return }
            let path = url.path
            guard byPath[path] == nil else { return }
            let bundle = Bundle(url: url)
            let bundleID = bundle?.bundleIdentifier ?? ""
            let displayName =
                (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ??
                (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String) ??
                url.deletingPathExtension().lastPathComponent
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            byPath[path] = DiscoveredApp(
                appName: trimmed.isEmpty ? url.deletingPathExtension().lastPathComponent : trimmed,
                bundleIdentifier: bundleID,
                appPath: path
            )
        }

        for dir in searchDirs {
            let dirURL = URL(fileURLWithPath: dir)
            guard let contents = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in contents {
                if item.pathExtension.lowercased() == "app" {
                    registerApp(at: item)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    // Check one nested level (e.g. /Applications/Setapp or JetBrains Toolbox folders)
                    if let subItems = try? fm.contentsOfDirectory(
                        at: item,
                        includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]
                    ) {
                        for sub in subItems where sub.pathExtension.lowercased() == "app" {
                            registerApp(at: sub)
                        }
                    }
                }
            }
        }

        // Also include running GUI apps (e.g. Finder in /System/Library/CoreServices/Finder.app)
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            if let url = running.bundleURL {
                registerApp(at: url)
            }
        }

        discoveredApps = byPath.values.sorted {
            $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending
        }
    }

    private func populateAppPopup() {
        let prevPath = (appPopup.selectedItem?.representedObject as? String)
        appPopup.removeAllItems()

        for app in discoveredApps {
            let item = NSMenuItem(title: app.appName, action: nil, keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: app.appPath)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.representedObject = app.appPath
            appPopup.menu?.addItem(item)
        }

        if let prevPath, let idx = discoveredApps.firstIndex(where: { $0.appPath == prevPath }) {
            appPopup.selectItem(at: idx)
        }
    }

    private func upsertBinding(key: String, appName: String, bundleIdentifier: String, appPath: String) {
        let normalizedKey = key.uppercased()
        settings.quickLaunchBindings.removeAll { $0.key.uppercased() == normalizedKey }
        settings.quickLaunchBindings.append(
            QuickLaunchBinding(
                key: normalizedKey,
                appName: appName,
                bundleIdentifier: bundleIdentifier,
                appPath: appPath
            )
        )
        settings.quickLaunchBindings.sort { QuickLaunchKey.sortOrder($0.key) < QuickLaunchKey.sortOrder($1.key) }
        applySettingsToControls()
        onSettingsChanged?(settings)

        if let rowIdx = settings.quickLaunchBindings.firstIndex(where: { $0.key == normalizedKey }) {
            bindingsTableView.selectRowIndexes(IndexSet(integer: rowIdx), byExtendingSelection: false)
            bindingsTableView.scrollRowToVisible(rowIdx)
            updateBindingTableFooter()
        }
    }

    private func pickApplicationFromPanel(forKey key: String) {
        let panel = NSOpenPanel()
        panel.title = "为按键 \(key) 选择应用"
        panel.prompt = "绑定"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let bundle = Bundle(url: url)
            let bundleID = bundle?.bundleIdentifier ?? ""
            let displayName =
                (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ??
                (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String) ??
                url.deletingPathExtension().lastPathComponent
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            self.upsertBinding(
                key: key,
                appName: trimmed.isEmpty ? url.deletingPathExtension().lastPathComponent : trimmed,
                bundleIdentifier: bundleID,
                appPath: url.path
            )
        }

        if let win = window {
            panel.beginSheetModal(for: win, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        settings.quickLaunchBindings.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < settings.quickLaunchBindings.count,
              let colID = tableColumn?.identifier.rawValue else { return nil }
        let binding = settings.quickLaunchBindings[row]

        switch colID {
        case "key":
            let cell = NSTableCellView()
            let badge = NSTextField(labelWithString: binding.key.uppercased())
            badge.font = .monospacedSystemFont(ofSize: 12.5, weight: .bold)
            badge.alignment = .center
            badge.textColor = .labelColor
            badge.frame = NSRect(x: 4, y: 5, width: 44, height: 18)
            cell.addSubview(badge)
            return cell

        case "app":
            let cell = NSTableCellView()
            let iconView = NSImageView(frame: NSRect(x: 2, y: 5, width: 18, height: 18))
            iconView.imageScaling = .scaleProportionallyUpOrDown
            if !binding.appPath.isEmpty && FileManager.default.fileExists(atPath: binding.appPath) {
                iconView.image = NSWorkspace.shared.icon(forFile: binding.appPath)
            } else if !binding.bundleIdentifier.isEmpty,
                      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: binding.bundleIdentifier) {
                iconView.image = NSWorkspace.shared.icon(forFile: url.path)
            } else {
                iconView.image = NSImage(systemSymbolName: "app", accessibilityDescription: nil)
            }
            cell.addSubview(iconView)

            let label = NSTextField(labelWithString: binding.appName)
            label.font = .systemFont(ofSize: 12.5, weight: .medium)
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: 26, y: 5, width: 158, height: 18)
            cell.addSubview(label)
            return cell

        case "path":
            let cell = NSTableCellView()
            let displayPath = binding.appPath.isEmpty ? binding.bundleIdentifier : binding.appPath
            let label = NSTextField(labelWithString: displayPath)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.frame = NSRect(x: 2, y: 6, width: 194, height: 16)
            cell.addSubview(label)
            return cell

        default:
            return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateBindingTableFooter()
        let row = bindingsTableView.selectedRow
        if row >= 0 && row < settings.quickLaunchBindings.count {
            let key = settings.quickLaunchBindings[row].key.uppercased()
            if let idx = QuickLaunchKey.allKeys.firstIndex(of: key) {
                keyPopup.selectItem(at: idx)
            }
            let path = settings.quickLaunchBindings[row].appPath
            if let appIdx = discoveredApps.firstIndex(where: { $0.appPath == path }) {
                appPopup.selectItem(at: appIdx)
            }
        }
    }

    // MARK: - Actions

    @objc private func handleTabChanged() {
        updateVisibleTab()
    }

    @objc private func handleWindowTriggerChanged() {
        let idx = windowTriggerPopup.indexOfSelectedItem
        guard idx >= 0 && idx < allTriggerChoices.count else { return }
        settings.setWindowTrigger(allTriggerChoices[idx])
        applySettingsToControls()
        onSettingsChanged?(settings)
    }

    @objc private func handleTabTriggerChanged() {
        let idx = tabTriggerPopup.indexOfSelectedItem
        guard idx >= 0 && idx < allTriggerChoices.count else { return }
        settings.setTabTrigger(allTriggerChoices[idx])
        applySettingsToControls()
        onSettingsChanged?(settings)
    }

    @objc private func handleLauncherTriggerChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard idx >= 0 && idx < doubleTapChoices.count else { return }
        settings.setLauncherTrigger(doubleTapChoices[idx])
        applySettingsToControls()
        onSettingsChanged?(settings)
    }

    @objc private func handleMergeTabsToggled() {
        settings.mergeSameAppWindowTabs = (mergeTabsCheckbox.state == .on)
        onSettingsChanged?(settings)
    }

    @objc private func handleSliderChanged() {
        let snapped = (delaySlider.integerValue / 10) * 10
        settings.fastSwitchDelayMs = snapped
        delayValueLabel.stringValue = snapped == 0 ? "0 ms（立即显示）" : "\(snapped) ms"
        onSettingsChanged?(settings)
    }

    @objc private func handleBindSelectedApp() {
        guard let key = selectedKeyFromPopup() else { return }
        let appIdx = appPopup.indexOfSelectedItem
        guard appIdx >= 0 && appIdx < discoveredApps.count else { return }
        let app = discoveredApps[appIdx]
        upsertBinding(
            key: key,
            appName: app.appName,
            bundleIdentifier: app.bundleIdentifier,
            appPath: app.appPath
        )
    }

    @objc private func handleBrowseAndBindApp() {
        guard let key = selectedKeyFromPopup() else { return }
        pickApplicationFromPanel(forKey: key)
    }

    @objc private func handleRefreshApps() {
        reloadInstalledApps()
        populateAppPopup()
    }

    @objc private func handleTableDoubleClick() {
        let row = bindingsTableView.clickedRow
        guard row >= 0 && row < settings.quickLaunchBindings.count else { return }
        pickApplicationFromPanel(forKey: settings.quickLaunchBindings[row].key)
    }

    @objc private func handleChangeSelectedRowApp() {
        let row = bindingsTableView.selectedRow
        guard row >= 0 && row < settings.quickLaunchBindings.count else { return }
        pickApplicationFromPanel(forKey: settings.quickLaunchBindings[row].key)
    }

    @objc private func handleRemoveSelectedBinding() {
        let row = bindingsTableView.selectedRow
        guard row >= 0 && row < settings.quickLaunchBindings.count else { return }
        settings.quickLaunchBindings.remove(at: row)
        applySettingsToControls()
        onSettingsChanged?(settings)
    }

    @objc private func handleAuthClick() { onOpenAccessibility?() }
    @objc private func handleDiagClick() { onRunDiagnosis?() }
    @objc private func handleLogClick() { onOpenLog?() }
    @objc private func handleQuitClick() { onQuit?() }
}

private final class DynamicCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        refreshAppearanceColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        refreshAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        refreshAppearanceColors()
    }

    private func refreshAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.6).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

private final class DynamicDotView: NSView {
    var fillColor: NSColor = .systemGray {
        didSet {
            needsDisplay = true
            refreshColor()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        refreshColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        refreshColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        refreshColor()
    }

    private func refreshColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
        }
    }
}

private final class KeyHandlingTableView: NSTableView {
    var onDeleteKeyPressed: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Delete (51) or Forward Delete (117) removes the selected binding
        if event.keyCode == 51 || event.keyCode == 117 {
            onDeleteKeyPressed?()
            return
        }
        super.keyDown(with: event)
    }
}
