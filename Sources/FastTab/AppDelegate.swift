import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var windowTracker: WindowTracker!
    private var tabProviderManager: TabProviderManager!
    private var switcherController: SwitcherController!
    private var hotkeyManager: HotkeyManager!
    private var settingsWindowController: SettingsWindowController!

    private var permissionTimer: Timer?

    private let kEnableCmdTab = "fasttab.enableCommandTab"
    private let kEnableOptTab = "fasttab.enableOptionTab"
    private let kFastSwitchDelay = "fasttab.fastSwitchDelayMs.v2"

    private var permissionMenuItem: NSMenuItem!
    private var cmdTabMenuItem: NSMenuItem!
    private var optTabMenuItem: NSMenuItem!
    private var fastSwitchMenuItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            kEnableCmdTab: true,
            kEnableOptTab: true,
            kFastSwitchDelay: 150
        ])

        let initialSettings = loadSettings()

        windowTracker = WindowTracker()
        tabProviderManager = TabProviderManager()
        switcherController = SwitcherController(
            windowTracker: windowTracker,
            tabProviderManager: tabProviderManager
        )
        switcherController.fastSwitchDelayMs = initialSettings.fastSwitchDelayMs
        switcherController.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }

        hotkeyManager = HotkeyManager()
        hotkeyManager.delegate = switcherController
        hotkeyManager.enableCommandTab = initialSettings.enableCommandTab
        hotkeyManager.enableOptionTab = initialSettings.enableOptionTab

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
        FastLog.info("FastTab launched (axTrusted=\(AXIsProcessTrusted()), delay=\(initialSettings.fastSwitchDelayMs)ms)")

        if !AXIsProcessTrusted() {
            openSettingsWindow()
        }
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
        FastTabSettings(
            enableCommandTab: UserDefaults.standard.bool(forKey: kEnableCmdTab),
            enableOptionTab: UserDefaults.standard.bool(forKey: kEnableOptTab),
            fastSwitchDelayMs: UserDefaults.standard.integer(forKey: kFastSwitchDelay)
        )
    }

    private func applySettings(_ s: FastTabSettings) {
        UserDefaults.standard.set(s.enableCommandTab, forKey: kEnableCmdTab)
        UserDefaults.standard.set(s.enableOptionTab, forKey: kEnableOptTab)
        UserDefaults.standard.set(s.fastSwitchDelayMs, forKey: kFastSwitchDelay)

        hotkeyManager.enableCommandTab = s.enableCommandTab
        hotkeyManager.enableOptionTab = s.enableOptionTab
        switcherController.fastSwitchDelayMs = s.fastSwitchDelayMs

        cmdTabMenuItem?.state = s.enableCommandTab ? .on : .off
        optTabMenuItem?.state = s.enableOptionTab ? .on : .off
        fastSwitchMenuItem?.title = "极速盲切延迟（当前 \(s.fastSwitchDelayMs)ms）"
        fastSwitchMenuItem?.state = s.fastSwitchDelayMs > 0 ? .on : .off
        settingsWindowController?.update(settings: s)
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

        permissionMenuItem = NSMenuItem(title: "检查辅助功能权限...", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        permissionMenuItem.target = self
        menu.addItem(permissionMenuItem)

        menu.addItem(.separator())

        cmdTabMenuItem = NSMenuItem(title: "启用 ⌘ + Tab 切换窗口", action: #selector(toggleCommandTab), keyEquivalent: "")
        cmdTabMenuItem.target = self
        cmdTabMenuItem.state = hotkeyManager.enableCommandTab ? .on : .off
        menu.addItem(cmdTabMenuItem)

        optTabMenuItem = NSMenuItem(title: "启用 ⌥ + Tab 切换页签 / 同应用窗口", action: #selector(toggleOptionTab), keyEquivalent: "")
        optTabMenuItem.target = self
        optTabMenuItem.state = hotkeyManager.enableOptionTab ? .on : .off
        menu.addItem(optTabMenuItem)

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
        settingsWindowController.showAndFocus()
    }

    @objc private func openAccessibilitySettings() {
        if AXIsProcessTrusted() {
            startHotkeyTapIfNeeded()
            updatePermissionStatusUI()
            return
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleCommandTab() {
        var s = loadSettings()
        s.enableCommandTab.toggle()
        applySettings(s)
    }

    @objc private func toggleOptionTab() {
        var s = loadSettings()
        s.enableOptionTab.toggle()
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
            let report = self.tabProviderManager.diagnoseFrontmostApp()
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
