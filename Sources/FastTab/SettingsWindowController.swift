import AppKit
import ApplicationServices

struct FastTabSettings {
    var windowTrigger: SwitchTrigger
    var tabTrigger: SwitchTrigger
    var fastSwitchDelayMs: Int
}

final class SettingsWindowController: NSWindowController {
    var onSettingsChanged: ((FastTabSettings) -> Void)?
    var onOpenAccessibility: (() -> Void)?
    var onRunDiagnosis: (() -> Void)?
    var onOpenLog: (() -> Void)?
    var onQuit: (() -> Void)?

    private var settings: FastTabSettings

    private let statusDot = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let authButton = NSButton(title: "打开系统设置", target: nil, action: nil)

    private let windowTriggerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let tabTriggerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let triggerChoices: [SwitchTrigger] = [.commandTab, .optionTab, .doubleCommand, .doubleOption, .disabled]

    private let delaySlider = NSSlider(value: 150, minValue: 0, maxValue: 400, target: nil, action: nil)
    private let delayValueLabel = NSTextField(labelWithString: "150 ms")

    init(settings: FastTabSettings) {
        self.settings = settings
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 356),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "FastTab 设置"
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        setupUI()
        applySettingsToControls()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(settings: FastTabSettings) {
        self.settings = settings
        applySettingsToControls()
    }

    func updatePermissionStatus(trusted: Bool, running: Bool) {
        if trusted && running {
            statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            statusLabel.stringValue = "辅助功能已授权 · 快捷键监听运行中"
            authButton.isHidden = true
        } else if trusted && !running {
            statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            statusLabel.stringValue = "已授权但事件监听未启动"
            authButton.title = "重试启动"
            authButton.isHidden = false
        } else {
            statusDot.layer?.backgroundColor = NSColor.systemRed.cgColor
            statusLabel.stringValue = "需要授予「辅助功能」权限才能拦截快捷键"
            authButton.title = "打开辅助功能设置"
            authButton.isHidden = false
        }
    }

    func showAndFocus() {
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Layout

    private func setupUI() {
        guard let content = window?.contentView else { return }

        // 1. Permission card
        let permBox = makeCard(frame: NSRect(x: 20, y: 274, width: 420, height: 62))
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 5
        statusDot.frame = NSRect(x: 14, y: 26, width: 10, height: 10)
        permBox.addSubview(statusDot)

        statusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        statusLabel.frame = NSRect(x: 32, y: 21, width: 245, height: 19)
        permBox.addSubview(statusLabel)

        authButton.bezelStyle = .rounded
        authButton.target = self
        authButton.action = #selector(handleAuthClick)
        authButton.frame = NSRect(x: 280, y: 15, width: 128, height: 30)
        permBox.addSubview(authButton)
        content.addSubview(permBox)

        // 2. Hotkey & Behavior card
        let mainBox = makeCard(frame: NSRect(x: 20, y: 84, width: 420, height: 178))

        let sectionTitle = NSTextField(labelWithString: "触发方式与响应设置")
        sectionTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        sectionTitle.frame = NSRect(x: 14, y: 148, width: 220, height: 20)
        mainBox.addSubview(sectionTitle)

        let windowLabel = NSTextField(labelWithString: "切换 App / 跨桌面窗口：")
        windowLabel.font = .systemFont(ofSize: 12.5)
        windowLabel.frame = NSRect(x: 14, y: 118, width: 215, height: 20)
        mainBox.addSubview(windowLabel)

        configureTriggerPopup(windowTriggerPopup, action: #selector(handleWindowTriggerChanged))
        windowTriggerPopup.frame = NSRect(x: 244, y: 114, width: 162, height: 26)
        mainBox.addSubview(windowTriggerPopup)

        let tabLabel = NSTextField(labelWithString: "切换页签 / 同应用窗口：")
        tabLabel.font = .systemFont(ofSize: 12.5)
        tabLabel.frame = NSRect(x: 14, y: 86, width: 215, height: 20)
        mainBox.addSubview(tabLabel)

        configureTriggerPopup(tabTriggerPopup, action: #selector(handleTabTriggerChanged))
        tabTriggerPopup.frame = NSRect(x: 244, y: 82, width: 162, height: 26)
        mainBox.addSubview(tabTriggerPopup)

        let delayLabel = NSTextField(labelWithString: "极速盲切延迟（仅按住模式）：")
        delayLabel.font = .systemFont(ofSize: 12.5)
        delayLabel.frame = NSRect(x: 14, y: 54, width: 215, height: 18)
        mainBox.addSubview(delayLabel)

        delayValueLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        delayValueLabel.alignment = .right
        delayValueLabel.frame = NSRect(x: 334, y: 54, width: 70, height: 18)
        mainBox.addSubview(delayValueLabel)

        delaySlider.target = self
        delaySlider.action = #selector(handleSliderChanged)
        delaySlider.isContinuous = true
        delaySlider.numberOfTickMarks = 9
        delaySlider.allowsTickMarkValuesOnly = false
        delaySlider.frame = NSRect(x: 14, y: 28, width: 390, height: 22)
        mainBox.addSubview(delaySlider)

        let tipLabel = NSTextField(labelWithString: "提示：双击 ⌘ / ⌥ 弹出常驻浮层 · Tab/↑↓/点击切换 · Enter 确认 · Esc 取消")
        tipLabel.font = .systemFont(ofSize: 11)
        tipLabel.textColor = .secondaryLabelColor
        tipLabel.frame = NSRect(x: 14, y: 8, width: 396, height: 16)
        mainBox.addSubview(tipLabel)

        content.addSubview(mainBox)

        // 3. Bottom utility bar
        let diagBtn = NSButton(title: "3 秒后诊断页签", target: self, action: #selector(handleDiagClick))
        diagBtn.bezelStyle = .rounded
        diagBtn.frame = NSRect(x: 20, y: 24, width: 124, height: 32)
        content.addSubview(diagBtn)

        let logBtn = NSButton(title: "查看性能日志", target: self, action: #selector(handleLogClick))
        logBtn.bezelStyle = .rounded
        logBtn.frame = NSRect(x: 152, y: 24, width: 112, height: 32)
        content.addSubview(logBtn)

        let quitBtn = NSButton(title: "退出 FastTab", target: self, action: #selector(handleQuitClick))
        quitBtn.bezelStyle = .rounded
        quitBtn.frame = NSRect(x: 336, y: 24, width: 104, height: 32)
        content.addSubview(quitBtn)
    }

    private func makeCard(frame: NSRect) -> NSView {
        let box = NSView(frame: frame)
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.6).cgColor
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor.separatorColor.cgColor
        return box
    }

    private func configureTriggerPopup(_ popup: NSPopUpButton, action: Selector) {
        popup.removeAllItems()
        for choice in triggerChoices {
            popup.addItem(withTitle: choice.displayName)
            popup.lastItem?.representedObject = choice.rawValue
        }
        popup.target = self
        popup.action = action
    }

    private func applySettingsToControls() {
        if let winIdx = triggerChoices.firstIndex(of: settings.windowTrigger) {
            windowTriggerPopup.selectItem(at: winIdx)
        }
        if let tabIdx = triggerChoices.firstIndex(of: settings.tabTrigger) {
            tabTriggerPopup.selectItem(at: tabIdx)
        }
        delaySlider.integerValue = settings.fastSwitchDelayMs
        delayValueLabel.stringValue = settings.fastSwitchDelayMs == 0 ? "0 ms（立即显示）" : "\(settings.fastSwitchDelayMs) ms"
    }

    // MARK: - Actions

    @objc private func handleWindowTriggerChanged() {
        let idx = windowTriggerPopup.indexOfSelectedItem
        guard idx >= 0 && idx < triggerChoices.count else { return }
        let selected = triggerChoices[idx]
        let previous = settings.windowTrigger
        settings.windowTrigger = selected
        if selected != .disabled && settings.tabTrigger == selected {
            settings.tabTrigger = previous
        }
        applySettingsToControls()
        onSettingsChanged?(settings)
    }

    @objc private func handleTabTriggerChanged() {
        let idx = tabTriggerPopup.indexOfSelectedItem
        guard idx >= 0 && idx < triggerChoices.count else { return }
        let selected = triggerChoices[idx]
        let previous = settings.tabTrigger
        settings.tabTrigger = selected
        if selected != .disabled && settings.windowTrigger == selected {
            settings.windowTrigger = previous
        }
        applySettingsToControls()
        onSettingsChanged?(settings)
    }

    @objc private func handleSliderChanged() {
        // Snap cleanly to 10ms steps
        let snapped = (delaySlider.integerValue / 10) * 10
        settings.fastSwitchDelayMs = snapped
        delayValueLabel.stringValue = snapped == 0 ? "0 ms（立即显示）" : "\(snapped) ms"
        onSettingsChanged?(settings)
    }

    @objc private func handleAuthClick() { onOpenAccessibility?() }
    @objc private func handleDiagClick() { onRunDiagnosis?() }
    @objc private func handleLogClick() { onOpenLog?() }
    @objc private func handleQuitClick() { onQuit?() }
}
