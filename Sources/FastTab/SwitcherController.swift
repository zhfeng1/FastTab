import AppKit

/// Core state machine coordinating Command+Tab (windows), Option+Tab (same-window tabs with fallback),
/// 80ms blind fast-switching, and HUD lifecycle.
final class SwitcherController: HotkeyManagerDelegate {
    private let windowTracker: WindowTracker
    private let tabProviderManager: TabProviderManager
    private let hud = SwitcherHUD()
    private let quickLaunchHUD = QuickLaunchHUD()

    /// Delay before showing HUD so quick taps switch instantly with zero visual flicker.
    var fastSwitchDelayMs: Int = 150
    var quickLaunchBindings: [QuickLaunchBinding] = []
    var onOpenSettings: (() -> Void)?
    var onOpenQuickLaunchSettings: (() -> Void)?
    /// Todo panel (owned by AppDelegate); opened by its own double-tap trigger and closed when any other HUD opens.
    var todoController: TodoController?

    private var sessionActive: Bool = false
    private var launcherActive: Bool = false
    private var currentMode: SwitcherMode?
    private var sessionTrigger: SwitchTrigger?
    private var items: [SwitcherItem] = []
    private var selectedIndex: Int = 0
    private var pendingShowWorkItem: DispatchWorkItem?

    var isSwitcherActive: Bool {
        sessionActive
    }

    var isLauncherActive: Bool {
        launcherActive
    }

    var activeModifier: ModifierKind? {
        sessionActive ? sessionTrigger?.modifierKind : nil
    }

    init(windowTracker: WindowTracker, tabProviderManager: TabProviderManager) {
        self.windowTracker = windowTracker
        self.tabProviderManager = tabProviderManager

        hud.onCommitIndex = { [weak self] idx in
            guard let self, self.sessionActive else { return }
            self.selectedIndex = idx
            self.commitSelection()
        }
        hud.onClickOutside = { [weak self] in
            guard let self, self.sessionActive else { return }
            self.cancelSession()
        }

        quickLaunchHUD.onSelectBinding = { [weak self] binding in
            guard let self, self.launcherActive else { return }
            self.cancelSession()
            self.launchOrFocus(binding: binding)
        }
        quickLaunchHUD.onOpenSettings = { [weak self] in
            guard let self else { return }
            self.cancelSession()
            (self.onOpenQuickLaunchSettings ?? self.onOpenSettings)?()
        }
        quickLaunchHUD.onClickOutside = { [weak self] in
            guard let self, self.launcherActive else { return }
            self.cancelSession()
        }
    }

    // MARK: - HotkeyManagerDelegate (called on Main RunLoop from CGEventTap)

    func hotkeyDidTrigger(action: SwitchActionKind, trigger: SwitchTrigger, reverse: Bool) {
        if action == .todo {
            if sessionActive || launcherActive { cancelSession() }
            todoController?.toggle()
            return
        }
        todoController?.dismiss()

        // Double-tapping the same trigger again while its sticky HUD is already open dismisses it cleanly
        if trigger.isDoubleTap, (sessionActive || launcherActive), sessionTrigger == trigger {
            cancelSession()
            return
        }

        switch action {
        case .windows:
            if launcherActive { cancelSession() }
            triggerWindowSwitcher(trigger: trigger, reverse: reverse)
        case .tabs:
            if launcherActive { cancelSession() }
            triggerTabSwitcher(trigger: trigger, reverse: reverse)
        case .launcher:
            guard trigger.isDoubleTap else { return }
            triggerQuickLauncher(trigger: trigger)
        case .todo:
            break
        }
    }

    private func triggerWindowSwitcher(trigger: SwitchTrigger, reverse: Bool) {
        if sessionActive, currentMode == .windows, !trigger.isDoubleTap {
            stepSelection(reverse: reverse)
            showHUDImmediatelyIfPending()
            return
        }

        // Start a new window switching session from hot in-memory MRU cache (<1ms)
        let t0 = CFAbsoluteTimeGetCurrent()
        let windows = windowTracker.cachedWindows()
        let lookupMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        guard !windows.isEmpty else {
            windowTracker.refreshAsync()
            return
        }

        let mapped = windows.enumerated().map { idx, win in
            let windowTitle = win.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = (!windowTitle.isEmpty && windowTitle != win.appName) ? windowTitle : ""
            return SwitcherItem(
                id: "win:\(win.windowID)",
                title: win.appName,
                subtitle: subtitle,
                icon: win.icon,
                isCurrent: idx == 0,
                isMinimized: win.isMinimized,
                badge: nil,
                payload: .window(win)
            )
        }

        FastLog.info("\(trigger.displayName) trigger(windows): count=\(mapped.count) lookup=\(lookupMs)ms top=\(windows.prefix(3).map(\.appName).joined(separator: ","))")
        startSession(mode: .windows, trigger: trigger, items: mapped, reverse: reverse)
    }

    private func triggerTabSwitcher(trigger: SwitchTrigger, reverse: Bool) {
        if sessionActive, let mode = currentMode, mode != .windows, !trigger.isDoubleTap {
            stepSelection(reverse: reverse)
            showHUDImmediatelyIfPending()
            return
        }

        guard let frontApp = windowTracker.frontmostApplication() else { return }
        let appName = frontApp.localizedName ?? "App"
        let bundleID = frontApp.bundleIdentifier ?? ""

        // 1. Try dedicated tab provider (Chromium, JetBrains, or native macOS NSWindow tabs)
        if tabProviderManager.isSupportedTabApp(bundleIdentifier: bundleID),
           let tabs = tabProviderManager.fetchTabs(for: frontApp, preferCache: true),
           tabs.count >= 2 {
            startSession(mode: .tabs(appName: appName, bundleIdentifier: bundleID), trigger: trigger, items: tabs, reverse: reverse)

            // Silently refresh tab list in background in case a new tab was just opened
            tabProviderManager.refreshCacheAsync(for: frontApp) { [weak self] freshTabs in
                guard let self,
                      self.sessionActive,
                      case .tabs(_, let activeBid) = self.currentMode,
                      activeBid == bundleID,
                      let freshTabs,
                      freshTabs.count >= 2 else {
                    return
                }
                let prevID = self.selectedIndex < self.items.count ? self.items[self.selectedIndex].id : nil
                if freshTabs.map(\.id) != self.items.map(\.id) {
                    self.items = freshTabs
                    if let prevID, let newIdx = freshTabs.firstIndex(where: { $0.id == prevID }) {
                        self.selectedIndex = newIdx
                    } else {
                        self.selectedIndex = min(self.selectedIndex, freshTabs.count - 1)
                    }
                    if self.hud.isVisible {
                        self.hud.show(mode: self.currentMode!, items: self.items, selectedIndex: self.selectedIndex)
                    }
                }
            }
            return
        }

        // 2. Fallback: same-app window switching (for non-tab apps or single-tab windows)
        let sameAppWindows = windowTracker.cachedWindows(forPID: frontApp.processIdentifier)
        guard !sameAppWindows.isEmpty else { return }

        let fallbackItems = sameAppWindows.enumerated().map { idx, win in
            SwitcherItem(
                id: "same:\(win.windowID)",
                title: win.displayTitle,
                subtitle: win.appName,
                icon: win.icon,
                isCurrent: idx == 0,
                isMinimized: win.isMinimized,
                badge: nil,
                payload: .tab(.fallbackWindow(win))
            )
        }

        startSession(
            mode: .sameAppWindows(appName: appName, bundleIdentifier: bundleID),
            trigger: trigger,
            items: fallbackItems,
            reverse: reverse
        )
    }

    func hotkeyDidReleaseModifier(_ modifier: ModifierKind) {
        guard sessionActive, sessionTrigger?.modifierKind == modifier else { return }
        commitSelection()
    }

    func hotkeyDidPressEscape() {
        cancelSession()
    }

    func hotkeyDidPressArrow(next: Bool) {
        guard sessionActive else { return }
        stepSelection(reverse: !next)
        showHUDImmediatelyIfPending()
    }

    func hotkeyDidPressCommit() {
        guard sessionActive else { return }
        commitSelection()
    }

    func hotkeyDidPressOpenSettings() {
        let fromLauncher = launcherActive
        cancelSession()
        if fromLauncher {
            (onOpenQuickLaunchSettings ?? onOpenSettings)?()
        } else {
            onOpenSettings?()
        }
    }

    func hotkeyDidPressLauncherKey(_ key: String) {
        guard launcherActive else { return }
        let normalized = key.uppercased()
        if let binding = quickLaunchBindings.first(where: { $0.key.uppercased() == normalized }) {
            cancelSession()
            launchOrFocus(binding: binding)
        } else {
            quickLaunchHUD.flashUnboundKey(normalized)
        }
    }

    private func triggerQuickLauncher(trigger: SwitchTrigger) {
        pendingShowWorkItem?.cancel()
        pendingShowWorkItem = nil
        hud.hide()

        sessionActive = false
        currentMode = nil
        items = []

        launcherActive = true
        sessionTrigger = trigger

        let runningBundleIDs = Set(
            NSWorkspace.shared.runningApplications.compactMap { app -> String? in
                guard !app.isTerminated else { return nil }
                return app.bundleIdentifier
            }
        )
        FastLog.info("\(trigger.displayName) trigger(launcher): bindings=\(quickLaunchBindings.count)")
        quickLaunchHUD.show(bindings: quickLaunchBindings, runningBundleIDs: runningBundleIDs)
    }

    private func launchOrFocus(binding: QuickLaunchBinding) {
        // 1. If the app already has a tracked window (including across Spaces or minimized), focus it instantly
        let windows = windowTracker.cachedWindows()
        if let match = windows.first(where: { win in
            if !binding.bundleIdentifier.isEmpty && win.bundleIdentifier == binding.bundleIdentifier {
                return true
            }
            if !binding.appPath.isEmpty,
               let running = NSRunningApplication(processIdentifier: win.pid),
               running.bundleURL?.path == binding.appPath {
                return true
            }
            return false
        }) {
            FastLog.info("QuickLaunch [\(binding.key)] focus existing window: \(binding.appName)")
            windowTracker.focus(window: match)
            return
        }

        // 2. Otherwise launch or reopen/unhide the application via NSWorkspace
        var resolvedURL: URL?
        if !binding.appPath.isEmpty && FileManager.default.fileExists(atPath: binding.appPath) {
            resolvedURL = URL(fileURLWithPath: binding.appPath)
        } else if !binding.bundleIdentifier.isEmpty {
            resolvedURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: binding.bundleIdentifier)
        }

        if let appURL = resolvedURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            FastLog.info("QuickLaunch [\(binding.key)] openApplication: \(binding.appName) (\(appURL.path))")
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
                if let error {
                    FastLog.info("QuickLaunch [\(binding.key)] failed: \(error.localizedDescription)")
                }
            }
            return
        }

        // 3. Fallback: activate running app by bundleIdentifier if bundle URL moved
        if !binding.bundleIdentifier.isEmpty,
           let running = NSRunningApplication.runningApplications(withBundleIdentifier: binding.bundleIdentifier).first {
            FastLog.info("QuickLaunch [\(binding.key)] activate running app: \(binding.appName)")
            running.unhide()
            running.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }
    }

    func hotkeyDidObserveExternalClose() {
        tabProviderManager.invalidateAllCaches()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            self?.windowTracker.refreshAsync()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.windowTracker.refreshAsync()
        }
    }

    func hotkeyDidPressCloseItem() {
        guard sessionActive, !items.isEmpty, selectedIndex < items.count else { return }
        showHUDImmediatelyIfPending()

        let target = items[selectedIndex]
        guard tabProviderManager.close(item: target, windowTracker: windowTracker) else { return }

        items.remove(at: selectedIndex)
        if items.isEmpty {
            cancelSession()
            return
        }
        selectedIndex = min(selectedIndex, items.count - 1)
        if let mode = currentMode {
            hud.show(mode: mode, items: items, selectedIndex: selectedIndex)
        }
    }

    // MARK: - Session State Transitions

    private func startSession(mode: SwitcherMode, trigger: SwitchTrigger, items: [SwitcherItem], reverse: Bool) {
        pendingShowWorkItem?.cancel()
        pendingShowWorkItem = nil

        self.sessionActive = true
        self.currentMode = mode
        self.sessionTrigger = trigger
        self.items = items

        if items.count <= 1 {
            self.selectedIndex = 0
        } else if case .tab(.agentAX) = items[0].payload, !items[0].isCurrent, !reverse {
            self.selectedIndex = 0
        } else {
            self.selectedIndex = reverse ? (items.count - 1) : 1
        }

        // Double-tap triggers open a sticky HUD immediately; hold-modifier triggers respect blind fast-switch delay
        if trigger.isDoubleTap || fastSwitchDelayMs <= 0 {
            hud.show(mode: mode, items: items, selectedIndex: selectedIndex)
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.sessionActive, let activeMode = self.currentMode else { return }
                self.hud.show(mode: activeMode, items: self.items, selectedIndex: self.selectedIndex)
            }
            pendingShowWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(fastSwitchDelayMs), execute: work)
        }
    }

    private func stepSelection(reverse: Bool) {
        guard !items.isEmpty else { return }
        if reverse {
            selectedIndex = (selectedIndex - 1 + items.count) % items.count
        } else {
            selectedIndex = (selectedIndex + 1) % items.count
        }
        if hud.isVisible {
            hud.updateSelection(index: selectedIndex)
        }
    }

    private func showHUDImmediatelyIfPending() {
        guard sessionActive, !hud.isVisible, let mode = currentMode else { return }
        pendingShowWorkItem?.cancel()
        pendingShowWorkItem = nil
        hud.show(mode: mode, items: items, selectedIndex: selectedIndex)
    }

    private func commitSelection() {
        pendingShowWorkItem?.cancel()
        pendingShowWorkItem = nil

        let chosen = (selectedIndex >= 0 && selectedIndex < items.count) ? items[selectedIndex] : nil
        sessionActive = false
        currentMode = nil
        sessionTrigger = nil
        items = []
        hud.hide()

        guard let chosen else { return }
        tabProviderManager.activate(item: chosen, windowTracker: windowTracker)
    }

    private func cancelSession() {
        pendingShowWorkItem?.cancel()
        pendingShowWorkItem = nil
        sessionActive = false
        launcherActive = false
        currentMode = nil
        sessionTrigger = nil
        items = []
        hud.hide()
        quickLaunchHUD.hide()
    }
}
