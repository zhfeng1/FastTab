import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var windowTracker: WindowTracker!
    private var tabProviderManager: TabProviderManager!
    private var switcherController: SwitcherController!
    private var hotkeyManager: HotkeyManager!
    private var settingsWindowController: SettingsWindowController!
    private var todoController: TodoController!

    private var permissionTimer: Timer?

    private let kEnableCmdTabLegacy = "fasttab.enableCommandTab"
    private let kEnableOptTabLegacy = "fasttab.enableOptionTab"
    private let kWindowTrigger = "fasttab.windowTrigger"
    private let kTabTrigger = "fasttab.tabTrigger"
    private let kLauncherTrigger = "fasttab.launcherTrigger"
    private let kTodoTrigger = "fasttab.todoTrigger"
    private let kQuickLaunchBindings = "fasttab.quickLaunchBindings"
    private let kMergeSameAppWindowTabs = "fasttab.mergeSameAppWindowTabs"
    private let kFastSwitchDelay = "fasttab.fastSwitchDelayMs.v2"

    private let triggerChoices = SwitchTrigger.allChoices
    private let doubleTapChoices = SwitchTrigger.doubleTapChoices

    private var permissionMenuItem: NSMenuItem!
    private var windowTriggerMenuItem: NSMenuItem!
    private var tabTriggerMenuItem: NSMenuItem!
    private var launcherTriggerMenuItem: NSMenuItem!
    private var todoTriggerMenuItem: NSMenuItem!
    private var openTodoMenuItem: NSMenuItem!
    private var mergeTabsMenuItem: NSMenuItem!
    private var fastSwitchMenuItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            kFastSwitchDelay: 150,
            kMergeSameAppWindowTabs: true
        ])

        let initialSettings = loadSettings()

        windowTracker = WindowTracker()
        tabProviderManager = TabProviderManager()
        tabProviderManager.mergeAllWindows = initialSettings.mergeSameAppWindowTabs
        switcherController = SwitcherController(
            windowTracker: windowTracker,
            tabProviderManager: tabProviderManager
        )
        switcherController.fastSwitchDelayMs = initialSettings.fastSwitchDelayMs
        switcherController.quickLaunchBindings = initialSettings.quickLaunchBindings
        switcherController.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }
        switcherController.onOpenQuickLaunchSettings = { [weak self] in
            self?.openQuickLaunchSettingsWindow()
        }

        todoController = TodoController(windowTracker: windowTracker, tabProviderManager: tabProviderManager)
        todoController.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }
        todoController.onPendingCountChanged = { [weak self] _ in
            self?.refreshTodoMenu()
        }
        switcherController.todoController = todoController

        hotkeyManager = HotkeyManager()
        hotkeyManager.delegate = switcherController
        hotkeyManager.windowTrigger = initialSettings.windowTrigger
        hotkeyManager.tabTrigger = initialSettings.tabTrigger
        hotkeyManager.launcherTrigger = initialSettings.launcherTrigger
        hotkeyManager.todoTrigger = initialSettings.todoTrigger
        todoController.trigger = initialSettings.todoTrigger

        settingsWindowController = SettingsWindowController(settings: initialSettings)
        settingsWindowController.onSettingsChanged = { [weak self] updated in
            self?.applySettings(updated)
        }
        settingsWindowController.onOpenAccessibility = { [weak self] in
            self?.openAccessibilitySettings()
        }
        settingsWindowController.onRunDiagnosis = { [weak self] in
            self?.runDelayedDiagnosis()
        }
        settingsWindowController.onOpenLog = { [weak self] in
            self?.openLogFile()
        }
        settingsWindowController.onQuit = { [weak self] in
            self?.quitApp()
        }

        setupStatusBar()
        ensurePermissionsAndStart()
        FastLog.info("FastTab launched (axTrusted=\(AXIsProcessTrusted()), win=\(initialSettings.windowTrigger.rawValue), tab=\(initialSettings.tabTrigger.rawValue), launcher=\(initialSettings.launcherTrigger.rawValue), todo=\(initialSettings.todoTrigger.rawValue), todos=\(todoController.store.items.count), bindings=\(initialSettings.quickLaunchBindings.count), delay=\(initialSettings.fastSwitchDelayMs)ms)")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        hotkeyManager?.stop()
    }

    // MARK: - Settings Sync

    private func loadSettings() -> FastTabSettings {
        let defaults = UserDefaults.standard

        let windowTrigger: SwitchTrigger
        if let raw = defaults.string(forKey: kWindowTrigger), let parsed = SwitchTrigger(rawValue: raw) {
            windowTrigger = parsed
        } else if defaults.object(forKey: kEnableCmdTabLegacy) != nil {
            windowTrigger = defaults.bool(forKey: kEnableCmdTabLegacy) ? .commandTab : .disabled
        } else {
            windowTrigger = .commandTab
        }

        let tabTrigger: SwitchTrigger
        if let raw = defaults.string(forKey: kTabTrigger), let parsed = SwitchTrigger(rawValue: raw) {
            tabTrigger = parsed
        } else if defaults.object(forKey: kEnableOptTabLegacy) != nil {
            tabTrigger = defaults.bool(forKey: kEnableOptTabLegacy) ? .optionTab : .disabled
        } else {
            tabTrigger = .optionTab
        }

        let launcherTrigger: SwitchTrigger
        if let raw = defaults.string(forKey: kLauncherTrigger),
           let parsed = SwitchTrigger(rawValue: raw),
           (parsed.isDoubleTap || parsed == .disabled) {
            launcherTrigger = parsed
        } else {
            // Default to an unused double-tap trigger so Quick Launch works out of the box without conflict
            let preferredOrder: [SwitchTrigger] = [.doubleOption, .doubleCommand, .doubleControl, .doubleShift]
            launcherTrigger = preferredOrder.first(where: { $0 != windowTrigger && $0 != tabTrigger }) ?? .disabled
        }

        let todoTrigger: SwitchTrigger
        if let raw = defaults.string(forKey: kTodoTrigger),
           let parsed = SwitchTrigger(rawValue: raw),
           (parsed.isDoubleTap || parsed == .disabled),
           parsed == .disabled || (parsed != windowTrigger && parsed != tabTrigger && parsed != launcherTrigger) {
            todoTrigger = parsed
        } else {
            // Default to double-tap Control; double-tap Shift is avoided because JetBrains uses it for Search Everywhere
            let preferredOrder: [SwitchTrigger] = [.doubleControl, .doubleOption, .doubleCommand]
            todoTrigger = preferredOrder.first(where: { $0 != windowTrigger && $0 != tabTrigger && $0 != launcherTrigger }) ?? .disabled
        }

        var quickLaunchBindings: [QuickLaunchBinding] = []
        if let data = defaults.data(forKey: kQuickLaunchBindings),
           let decoded = try? JSONDecoder().decode([QuickLaunchBinding].self, from: data) {
            quickLaunchBindings = decoded.sorted { QuickLaunchKey.sortOrder($0.key) < QuickLaunchKey.sortOrder($1.key) }
        }

        return FastTabSettings(
            windowTrigger: windowTrigger,
            tabTrigger: tabTrigger,
            launcherTrigger: launcherTrigger,
            todoTrigger: todoTrigger,
            quickLaunchBindings: quickLaunchBindings,
            mergeSameAppWindowTabs: defaults.bool(forKey: kMergeSameAppWindowTabs),
            fastSwitchDelayMs: defaults.integer(forKey: kFastSwitchDelay)
        )
    }

    private func applySettings(_ s: FastTabSettings) {
        var normalized = s
        if !normalized.launcherTrigger.isDoubleTap && normalized.launcherTrigger != .disabled {
            normalized.launcherTrigger = .disabled
        }
        if !normalized.todoTrigger.isDoubleTap && normalized.todoTrigger != .disabled {
            normalized.todoTrigger = .disabled
        }
        normalized.quickLaunchBindings.sort { QuickLaunchKey.sortOrder($0.key) < QuickLaunchKey.sortOrder($1.key) }

        UserDefaults.standard.set(normalized.windowTrigger.rawValue, forKey: kWindowTrigger)
        UserDefaults.standard.set(normalized.tabTrigger.rawValue, forKey: kTabTrigger)
        UserDefaults.standard.set(normalized.launcherTrigger.rawValue, forKey: kLauncherTrigger)
        UserDefaults.standard.set(normalized.todoTrigger.rawValue, forKey: kTodoTrigger)
        UserDefaults.standard.set(normalized.mergeSameAppWindowTabs, forKey: kMergeSameAppWindowTabs)
        UserDefaults.standard.set(normalized.fastSwitchDelayMs, forKey: kFastSwitchDelay)
        if let encoded = try? JSONEncoder().encode(normalized.quickLaunchBindings) {
            UserDefaults.standard.set(encoded, forKey: kQuickLaunchBindings)
        }

        hotkeyManager.windowTrigger = normalized.windowTrigger
        hotkeyManager.tabTrigger = normalized.tabTrigger
        hotkeyManager.launcherTrigger = normalized.launcherTrigger
        hotkeyManager.todoTrigger = normalized.todoTrigger
        todoController.trigger = normalized.todoTrigger
        tabProviderManager.mergeAllWindows = normalized.mergeSameAppWindowTabs
        switcherController.fastSwitchDelayMs = normalized.fastSwitchDelayMs
        switcherController.quickLaunchBindings = normalized.quickLaunchBindings

        refreshTriggerMenus(settings: normalized)
        mergeTabsMenuItem?.state = normalized.mergeSameAppWindowTabs ? .on : .off
        fastSwitchMenuItem?.title = "极速盲切延迟（当前 \(normalized.fastSwitchDelayMs)ms）"
        fastSwitchMenuItem?.state = normalized.fastSwitchDelayMs > 0 ? .on : .off
        settingsWindowController?.update(settings: normalized)
    }

    private func refreshTriggerMenus(settings s: FastTabSettings) {
        windowTriggerMenuItem?.title = "切换 App / 窗口：\(s.windowTrigger.displayName)"
        if let sub = windowTriggerMenuItem?.submenu {
            for item in sub.items {
                item.state = (item.representedObject as? String) == s.windowTrigger.rawValue ? .on : .off
            }
        }
        tabTriggerMenuItem?.title = "切换页签 / 同应用：\(s.tabTrigger.displayName)"
        if let sub = tabTriggerMenuItem?.submenu {
            for item in sub.items {
                item.state = (item.representedObject as? String) == s.tabTrigger.rawValue ? .on : .off
            }
        }
        launcherTriggerMenuItem?.title = "快速启动应用：\(s.launcherTrigger.displayName)"
        if let sub = launcherTriggerMenuItem?.submenu {
            for item in sub.items {
                item.state = (item.representedObject as? String) == s.launcherTrigger.rawValue ? .on : .off
            }
        }
        todoTriggerMenuItem?.title = "待办清单：\(s.todoTrigger.displayName)"
        if let sub = todoTriggerMenuItem?.submenu {
            for item in sub.items {
                item.state = (item.representedObject as? String) == s.todoTrigger.rawValue ? .on : .off
            }
        }
        refreshTodoMenu()
    }

    // MARK: - Menu Bar UI

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            if let img = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "FastTab")?.withSymbolConfiguration(cfg) {
                img.isTemplate = true
                button.image = img
                button.imagePosition = .imageOnly
            } else {
                button.title = "FT"
            }
            button.toolTip = "FastTab — 极速窗口 & 页签切换"
        }

        let menu = NSMenu()

        let settingsItem = NSMenuItem(title: "偏好设置...", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        openTodoMenuItem = NSMenuItem(title: "打开待办清单", action: #selector(openTodoPanel), keyEquivalent: "")
        openTodoMenuItem.target = self
        menu.addItem(openTodoMenuItem)

        permissionMenuItem = NSMenuItem(title: "检查辅助功能权限...", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        permissionMenuItem.target = self
        menu.addItem(permissionMenuItem)

        menu.addItem(.separator())

        windowTriggerMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        windowTriggerMenuItem.submenu = makeTriggerSubmenu(choices: triggerChoices, action: #selector(selectWindowTriggerFromMenu(_:)))
        menu.addItem(windowTriggerMenuItem)

        tabTriggerMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        tabTriggerMenuItem.submenu = makeTriggerSubmenu(choices: triggerChoices, action: #selector(selectTabTriggerFromMenu(_:)))
        menu.addItem(tabTriggerMenuItem)

        launcherTriggerMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        launcherTriggerMenuItem.submenu = makeTriggerSubmenu(choices: doubleTapChoices, action: #selector(selectLauncherTriggerFromMenu(_:)))
        menu.addItem(launcherTriggerMenuItem)

        todoTriggerMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        todoTriggerMenuItem.submenu = makeTriggerSubmenu(choices: doubleTapChoices, action: #selector(selectTodoTriggerFromMenu(_:)))
        menu.addItem(todoTriggerMenuItem)

        refreshTriggerMenus(settings: loadSettings())

        mergeTabsMenuItem = NSMenuItem(title: "跨窗口合并同应用页签", action: #selector(toggleMergeSameAppWindowTabs), keyEquivalent: "")
        mergeTabsMenuItem.target = self
        mergeTabsMenuItem.state = tabProviderManager.mergeAllWindows ? .on : .off
        menu.addItem(mergeTabsMenuItem)

        let delay = switcherController.fastSwitchDelayMs
        fastSwitchMenuItem = NSMenuItem(title: "极速盲切延迟（当前 \(delay)ms）", action: #selector(toggleFastSwitch), keyEquivalent: "")
        fastSwitchMenuItem.target = self
        fastSwitchMenuItem.state = delay > 0 ? .on : .off
        menu.addItem(fastSwitchMenuItem)

        menu.addItem(.separator())

        let diagItem = NSMenuItem(title: "3 秒后诊断前台窗口页签（复制日志）", action: #selector(runDelayedDiagnosis), keyEquivalent: "")
        diagItem.target = self
        menu.addItem(diagItem)

        let logItem = NSMenuItem(title: "打开性能日志 (FastTab.log)", action: #selector(openLogFile), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        let refreshItem = NSMenuItem(title: "立即刷新窗口索引", action: #selector(refreshIndexNow), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 FastTab", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    // MARK: - Permissions & Event Tap Lifecycle

    private func ensurePermissionsAndStart() {
        if AXIsProcessTrusted() {
            startHotkeyTapIfNeeded()
            updatePermissionStatusUI()
        } else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            updatePermissionStatusUI()

            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
                guard let self else { return }
                if AXIsProcessTrusted() {
                    timer.invalidate()
                    self.permissionTimer = nil
                    self.startHotkeyTapIfNeeded()
                    self.windowTracker.refreshAsync()
                }
                self.updatePermissionStatusUI()
            }
        }
    }

    private func startHotkeyTapIfNeeded() {
        if !hotkeyManager.isRunning {
            _ = hotkeyManager.start()
        }
    }

    private func updatePermissionStatusUI() {
        let trusted = AXIsProcessTrusted()
        let running = hotkeyManager.isRunning
        if trusted && running {
            permissionMenuItem.title = "✓ 辅助功能已授权 · 监听运行中"
            permissionMenuItem.isEnabled = false
        } else if trusted && !running {
            permissionMenuItem.title = "⚠ 已授权但事件监听未启动（点击重试）"
            permissionMenuItem.isEnabled = true
        } else {
            permissionMenuItem.title = "⚠ 需授予「辅助功能」权限（点击打开设置）"
            permissionMenuItem.isEnabled = true
        }
        settingsWindowController?.updatePermissionStatus(trusted: trusted, running: running)
    }

    // MARK: - Actions

    @objc private func openSettingsWindow() {
        updatePermissionStatusUI()
        settingsWindowController.showAndFocus(tab: .general)
    }

    @objc private func openQuickLaunchSettingsWindow() {
        updatePermissionStatusUI()
        settingsWindowController.showAndFocus(tab: .quickLaunch)
    }

    @objc private func openAccessibilitySettings() {
        if AXIsProcessTrusted() {
            startHotkeyTapIfNeeded()
            updatePermissionStatusUI()
            return
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            settingsWindowController.window?.orderBack(nil)
            NSWorkspace.shared.open(url)
        }
    }

    private func makeTriggerSubmenu(choices: [SwitchTrigger], action: Selector) -> NSMenu {
        let submenu = NSMenu()
        for choice in choices {
            let item = NSMenuItem(title: choice.displayName, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            submenu.addItem(item)
        }
        return submenu
    }

    @objc private func selectWindowTriggerFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let selected = SwitchTrigger(rawValue: raw) else { return }
        var s = loadSettings()
        s.setWindowTrigger(selected)
        applySettings(s)
    }

    @objc private func selectTabTriggerFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let selected = SwitchTrigger(rawValue: raw) else { return }
        var s = loadSettings()
        s.setTabTrigger(selected)
        applySettings(s)
    }

    @objc private func selectLauncherTriggerFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let selected = SwitchTrigger(rawValue: raw) else { return }
        var s = loadSettings()
        s.setLauncherTrigger(selected)
        applySettings(s)
    }

    @objc private func selectTodoTriggerFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let selected = SwitchTrigger(rawValue: raw) else { return }
        var s = loadSettings()
        s.setTodoTrigger(selected)
        applySettings(s)
    }

    @objc private func openTodoPanel() {
        // Defer so the status menu finishes closing and the previous app is frontmost again
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.todoController.show()
        }
    }

    private func refreshTodoMenu() {
        guard let todoController else { return }
        let pending = todoController.store.pendingCount
        openTodoMenuItem?.title = pending > 0 ? "打开待办清单（\(pending) 项未完成）" : "打开待办清单"
    }

    @objc private func toggleMergeSameAppWindowTabs() {
        var s = loadSettings()
        s.mergeSameAppWindowTabs.toggle()
        applySettings(s)
    }

    @objc private func toggleFastSwitch() {
        var s = loadSettings()
        s.fastSwitchDelayMs = s.fastSwitchDelayMs > 0 ? 0 : 150
        applySettings(s)
    }

    @objc private func refreshIndexNow() {
        windowTracker.refreshAsync()
    }

    @objc private func openLogFile() {
        FastLog.info("User opened log file")
        NSWorkspace.shared.open(FastLog.logFileURL)
    }

    @objc private func runDelayedDiagnosis() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self else { return }
            var report = self.tabProviderManager.diagnoseFrontmostApp()
            if let front = NSWorkspace.shared.frontmostApplication,
               TodoNavigator.isClaudeApp(bundleIdentifier: front.bundleIdentifier ?? "", appName: front.localizedName) {
                report += "\n\n" + self.todoController.diagnoseClaude(app: front)
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)

            let alert = NSAlert()
            alert.messageText = "FastTab 前台窗口页签诊断（已复制）"
            alert.informativeText = report
            alert.alertStyle = .informational
            alert.addButton(withTitle: "好")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
