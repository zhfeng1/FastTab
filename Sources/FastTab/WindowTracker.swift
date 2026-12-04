import AppKit
import ApplicationServices

/// Maintains a hot, MRU-ordered cache of windows across all Spaces so Command+Tab opens in <5ms.
final class WindowTracker {
    private let stateLock = NSLock()
    /// Dedicated high-priority queue ONLY for window focusing/closing — NEVER blocked by background syncs!
    private let focusQueue = DispatchQueue(label: "com.fasttab.window-focus", qos: .userInteractive)
    /// Separate low-priority queue for background AX/CGWindowList polling.
    private let syncQueue = DispatchQueue(label: "com.fasttab.window-sync", qos: .utility)

    private var mruOrder: [CGWindowID] = []
    private var windowsByID: [CGWindowID: WindowInfo] = [:]
    private var axElementCache: [CGWindowID: AXUIElement] = [:]
    private var appIconCache: [pid_t: NSImage] = [:]
    private var axObservers: [pid_t: AXObserver] = [:]
    private var refreshTimer: DispatchSourceTimer?
    private var syncPendingWork: DispatchWorkItem?

    private let ownPID = ProcessInfo.processInfo.processIdentifier

    init() {
        setupWorkspaceObservers()
        startBackgroundRefresh()
        refreshAsync()
    }

    deinit {
        refreshTimer?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: - Public API

    /// Instant snapshot from hot memory cache (non-blocking, <1ms), pruning any dead/closed windows on the fly.
    func cachedWindows() -> [WindowInfo] {
        stateLock.lock()
        let order = mruOrder
        let map = windowsByID
        stateLock.unlock()

        var alive: [WindowInfo] = []
        var deadIDs: [CGWindowID] = []

        for wid in order {
            guard let info = map[wid] else { continue }
            guard let app = NSRunningApplication(processIdentifier: info.pid), !app.isTerminated else {
                deadIDs.append(wid)
                continue
            }
            // Fast sub-millisecond liveness check via SkyLight spaces (minimized windows may report no space, so keep minimized)
            if !info.isMinimized && !PrivateAPIs.windowExistsInAnySpace(wid) {
                deadIDs.append(wid)
                continue
            }
            alive.append(info)
        }

        if !deadIDs.isEmpty {
            let deadSet = Set(deadIDs)
            stateLock.lock()
            mruOrder.removeAll { deadSet.contains($0) }
            for wid in deadIDs {
                windowsByID.removeValue(forKey: wid)
                axElementCache.removeValue(forKey: wid)
            }
            stateLock.unlock()
        }

        // Guarantee frontmost app's active window is at index 0 so index 1 never points back to self
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier != ownPID,
           let first = alive.first,
           first.pid != frontApp.processIdentifier,
           let frontIdx = alive.firstIndex(where: { $0.pid == frontApp.processIdentifier }) {
            let frontWin = alive.remove(at: frontIdx)
            alive.insert(frontWin, at: 0)
        }

        return alive
    }

    /// Instant snapshot of windows belonging to a specific PID (for Option+Tab fallback).
    func cachedWindows(forPID pid: pid_t) -> [WindowInfo] {
        cachedWindows().filter { $0.pid == pid }
    }

    func frontmostApplication() -> NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication
    }

    func refreshAsync(delay: TimeInterval = 0) {
        syncQueue.async { [weak self] in
            guard let self else { return }
            self.syncPendingWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.syncAllWindows()
            }
            self.syncPendingWork = work
            if delay <= 0 {
                self.syncQueue.async(execute: work)
            } else {
                self.syncQueue.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }

    /// Focuses a window immediately on a dedicated high-priority queue (never blocked by background sync).
    func focus(window: WindowInfo) {
        let t0 = CFAbsoluteTimeGetCurrent()
        // Optimistic MRU update so rapid double-taps immediately see the new order
        promoteToMRUFront(windowID: window.windowID)

        focusQueue.async { [weak self] in
            guard let self else { return }
            guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else {
                self.evictWindow(windowID: window.windowID)
                FastLog.info("focus aborted (terminated): \(window.appName) wid=\(window.windowID)")
                return
            }

            let tStart = CFAbsoluteTimeGetCurrent()
            let queueDelayMs = Int((tStart - t0) * 1000)

            // 1. Fast liveness check via SkyLight (<0.2ms) unless minimized
            let existsInSpace = PrivateAPIs.windowExistsInAnySpace(window.windowID)
            if !existsInSpace && !window.isMinimized {
                if self.resolveAXWindow(pid: window.pid, windowID: window.windowID, titleHint: window.title) == nil {
                    self.evictWindow(windowID: window.windowID)
                    self.refreshAsync()
                    FastLog.info("focus evicted zombie: \(window.appName) wid=\(window.windowID)")
                    return
                }
            }

            // 2. If minimized, unminimize first via cached/resolved AX element
            var axWin = window.axElement
            if window.isMinimized {
                if axWin == nil {
                    axWin = self.resolveAXWindow(pid: window.pid, windowID: window.windowID, titleHint: window.title)
                }
                if let axWin {
                    AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
            }

            // 3. Instant SkyLight single-window focus (<1ms, zero AX wait!)
            let tSLPS0 = CFAbsoluteTimeGetCurrent()
            let slpsOK = PrivateAPIs.focusWindow(pid: window.pid, windowID: window.windowID)
            let slpsMs = Int((CFAbsoluteTimeGetCurrent() - tSLPS0) * 1000)

            if !slpsOK || app.isHidden {
                DispatchQueue.main.async {
                    if app.isHidden { app.unhide() }
                    app.activate(options: [.activateIgnoringOtherApps])
                }
            }

            // 4. AXRaise using cached AXUIElement (only resolve lazily if missing or raise fails)
            let tAX0 = CFAbsoluteTimeGetCurrent()
            var axErr: AXError = .failure
            if let cachedAX = axWin {
                AXUIElementSetAttributeValue(cachedAX, kAXMainAttribute as CFString, kCFBooleanTrue)
                axErr = AXUIElementPerformAction(cachedAX, kAXRaiseAction as CFString)
            }
            if axErr != .success {
                if let resolved = self.resolveAXWindow(pid: window.pid, windowID: window.windowID, titleHint: window.title) {
                    AXUIElementSetAttributeValue(resolved, kAXMainAttribute as CFString, kCFBooleanTrue)
                    axErr = AXUIElementPerformAction(resolved, kAXRaiseAction as CFString)
                }
            }
            let axMs = Int((CFAbsoluteTimeGetCurrent() - tAX0) * 1000)
            let totalMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)

            FastLog.info("focus \(window.appName) wid=\(window.windowID) total=\(totalMs)ms (queue=\(queueDelayMs)ms slps=\(slpsMs)ms[ok=\(slpsOK)] ax=\(axMs)ms[err=\(axErr.rawValue)])")
        }
    }

    private func evictWindow(windowID: CGWindowID) {
        stateLock.lock()
        windowsByID.removeValue(forKey: windowID)
        mruOrder.removeAll { $0 == windowID }
        axElementCache.removeValue(forKey: windowID)
        stateLock.unlock()
    }

    /// Closes a window via its AX close button.
    func close(window: WindowInfo) {
        focusQueue.async { [weak self] in
            guard let self else { return }
            let axWin = window.axElement ?? self.resolveAXWindow(pid: window.pid, windowID: window.windowID, titleHint: window.title)
            guard let axWin else { return }

            var closeBtnRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axWin, kAXCloseButtonAttribute as CFString, &closeBtnRef) == .success,
               let closeBtn = closeBtnRef {
                AXUIElementPerformAction(closeBtn as! AXUIElement, kAXPressAction as CFString)
            }

            self.evictWindow(windowID: window.windowID)
        }
    }

    // MARK: - Observers

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(handleAppActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleAppLaunchedOrTerminated(_:)), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleAppLaunchedOrTerminated(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleSpaceChanged(_:)), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    private func startBackgroundRefresh() {
        let timer = DispatchSource.makeTimerSource(queue: syncQueue)
        timer.schedule(deadline: .now() + 1.5, repeating: 3.0, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            self?.syncAllWindows()
        }
        timer.resume()
        refreshTimer = timer
    }

    @objc private func handleAppActivated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        let pid = app.processIdentifier
        guard pid != ownPID, app.activationPolicy == .regular else { return }

        syncQueue.async { [weak self] in
            guard let self else { return }
            self.installAXObserverIfNeeded(for: pid)
            self.recordFocusedWindow(for: pid)
            self.refreshAsync(delay: 0.2)
        }
    }

    @objc private func handleAppLaunchedOrTerminated(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           notification.name == NSWorkspace.didTerminateApplicationNotification {
            let pid = app.processIdentifier
            syncQueue.async { [weak self] in
                self?.removeAXObserver(for: pid)
                self?.syncAllWindows()
            }
        } else {
            refreshAsync(delay: 0.2)
        }
    }

    @objc private func handleSpaceChanged(_ notification: Notification) {
        refreshAsync(delay: 0.1)
    }

    // MARK: - AXObserver (instant MRU tracking for same-app window switches)

    private func installAXObserverIfNeeded(for pid: pid_t) {
        guard AXIsProcessTrusted() else { return }
        if axObservers[pid] != nil { return }

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
            tracker.handleAXNotification(element: element, notification: notification as String)
        }

        let err = AXObserverCreate(pid, callback, &observer)
        guard err == .success, let observer else { return }

        let axApp = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let notifications = [
            kAXFocusedWindowChangedNotification,
            kAXMainWindowChangedNotification,
            kAXWindowCreatedNotification,
            kAXUIElementDestroyedNotification,
            kAXTitleChangedNotification
        ]
        for notif in notifications {
            AXObserverAddNotification(observer, axApp, notif as CFString, refcon)
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        axObservers[pid] = observer
    }

    private func removeAXObserver(for pid: pid_t) {
        if let observer = axObservers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        stateLock.lock()
        appIconCache.removeValue(forKey: pid)
        stateLock.unlock()
    }

    private func handleAXNotification(element: AXUIElement, notification: String) {
        if notification == kAXUIElementDestroyedNotification {
            if let wid = PrivateAPIs.windowID(for: element) {
                evictWindow(windowID: wid)
            }
            refreshAsync(delay: 0.08)
        } else if notification == kAXFocusedWindowChangedNotification || notification == kAXMainWindowChangedNotification {
            if let wid = PrivateAPIs.windowID(for: element) {
                promoteToMRUFront(windowID: wid)
            }
            refreshAsync(delay: 0.25)
        } else {
            // Debounce noisy title-changed events (e.g. terminal/browser title updates)
            refreshAsync(delay: 0.5)
        }
    }

    private func recordFocusedWindow(for pid: pid_t) {
        guard AXIsProcessTrusted() else { return }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)

        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let focused = focusedRef {
            let axWin = focused as! AXUIElement
            if let wid = PrivateAPIs.windowID(for: axWin) {
                stateLock.lock()
                axElementCache[wid] = axWin
                stateLock.unlock()
                promoteToMRUFront(windowID: wid)
            }
        }
    }

    private func promoteToMRUFront(windowID: CGWindowID) {
        let now = Date().timeIntervalSinceReferenceDate
        stateLock.lock()
        mruOrder.removeAll { $0 == windowID }
        mruOrder.insert(windowID, at: 0)
        if var info = windowsByID[windowID] {
            info.lastFocusedAt = now
            windowsByID[windowID] = info
        }
        stateLock.unlock()
    }

    // MARK: - Window Synchronization (CGWindowList + AXUIElement across all Spaces)

    private func syncAllWindows() {
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated
        }
        var appsByPID: [pid_t: NSRunningApplication] = [:]
        for app in runningApps {
            appsByPID[app.processIdentifier] = app
            installAXObserverIfNeeded(for: app.processIdentifier)
        }

        let axTrusted = AXIsProcessTrusted()

        // 1. Collect AX windows from all regular running apps (gives accurate titles, minimized state, and AXUIElement)
        struct AXWindowRecord {
            let windowID: CGWindowID
            let pid: pid_t
            let title: String
            let isMinimized: Bool
            let element: AXUIElement
        }
        var axRecordsByID: [CGWindowID: AXWindowRecord] = [:]

        if axTrusted {
            for app in runningApps {
                let pid = app.processIdentifier
                let axApp = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(axApp, 0.2)

                var winsRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
                      let axWins = winsRef as? [AXUIElement] else {
                    continue
                }

                for axWin in axWins {
                    guard let wid = PrivateAPIs.windowID(for: axWin) else { continue }

                    // Filter out non-standard floating/popover/tooltip windows
                    var subroleRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(axWin, kAXSubroleAttribute as CFString, &subroleRef)
                    let subrole = subroleRef as? String ?? ""
                    if !subrole.isEmpty && subrole != kAXStandardWindowSubrole && subrole != kAXDialogSubrole {
                        continue
                    }

                    // Filter tiny helper windows
                    var sizeRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(axWin, kAXSizeAttribute as CFString, &sizeRef) == .success,
                       let sizeVal = sizeRef {
                        var size = CGSize.zero
                        if AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
                           size.width < 120 || size.height < 80 {
                            continue
                        }
                    }

                    var titleRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(axWin, kAXTitleAttribute as CFString, &titleRef)
                    let title = titleRef as? String ?? ""

                    var minRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(axWin, kAXMinimizedAttribute as CFString, &minRef)
                    let isMinimized = (minRef as? Bool) ?? false

                    axRecordsByID[wid] = AXWindowRecord(
                        windowID: wid,
                        pid: pid,
                        title: title,
                        isMinimized: isMinimized,
                        element: axWin
                    )
                }
            }
        }

        // 2. Collect CGWindowList across ALL Spaces (using SkyLight space membership to eliminate closed/ghost windows)
        let cgOptions: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        let cgList = (CGWindowListCopyWindowInfo(cgOptions, kCGNullWindowID) as? [[String: Any]]) ?? []
        let currentSpaceID = PrivateAPIs.activeSpaceID()

        var discovered: [CGWindowID: WindowInfo] = [:]
        var cgDiscoveryOrder: [CGWindowID] = []

        stateLock.lock()
        let prevWindows = windowsByID
        let prevAXCache = axElementCache
        let prevOrder = mruOrder
        stateLock.unlock()

        for entry in cgList {
            guard let widNum = entry[kCGWindowNumber as String] as? UInt32,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let app = appsByPID[pid] else {
                continue
            }

            let wid = CGWindowID(widNum)
            if discovered[wid] != nil { continue }

            // Check geometry
            if let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
               let width = boundsDict["Width"] as? Double,
               let height = boundsDict["Height"] as? Double {
                if width < 120 || height < 80 { continue }
            }

            let axRec = axRecordsByID[wid]
            let cgTitle = (entry[kCGWindowName as String] as? String) ?? ""

            // Skip ghost/invisible CG windows (layer 0 zero-alpha)
            if let alpha = entry[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }

            // Distinguish REAL off-Space windows from CLOSED/ghost backing windows:
            // - If axRec != nil -> verified real window via Accessibility.
            // - If axRec == nil -> must belong to a valid Space, AND if axTrusted on currentSpace,
            //   a window tagged to currentSpace without an AX entry is a closed/hidden helper surface!
            if axRec == nil {
                let spaces = PrivateAPIs.spaceIDs(for: wid)
                if spaces.isEmpty {
                    continue
                }
                if axTrusted, let curSpace = currentSpaceID, spaces.contains(curSpace) {
                    continue
                }
            }

            let title: String
            if let axTitle = axRec?.title, !axTitle.isEmpty {
                title = axTitle
            } else if !cgTitle.isEmpty {
                title = cgTitle
            } else if let prevTitle = prevWindows[wid]?.title, !prevTitle.isEmpty {
                title = prevTitle
            } else {
                title = app.localizedName ?? ""
            }

            let icon = iconForApp(app)
            let info = WindowInfo(
                windowID: wid,
                pid: pid,
                appName: app.localizedName ?? "App",
                bundleIdentifier: app.bundleIdentifier ?? "",
                title: title,
                isMinimized: axRec?.isMinimized ?? prevWindows[wid]?.isMinimized ?? false,
                axElement: axRec?.element ?? prevAXCache[wid],
                icon: icon,
                lastFocusedAt: prevWindows[wid]?.lastFocusedAt ?? 0
            )
            discovered[wid] = info
            cgDiscoveryOrder.append(wid)
        }

        // 3. Also include any minimized or AX-only windows not present in CGWindowList
        for (wid, axRec) in axRecordsByID where discovered[wid] == nil {
            guard let app = appsByPID[axRec.pid] else { continue }
            let icon = iconForApp(app)
            discovered[wid] = WindowInfo(
                windowID: wid,
                pid: axRec.pid,
                appName: app.localizedName ?? "App",
                bundleIdentifier: app.bundleIdentifier ?? "",
                title: axRec.title.isEmpty ? (app.localizedName ?? "App") : axRec.title,
                isMinimized: axRec.isMinimized,
                axElement: axRec.element,
                icon: icon,
                lastFocusedAt: prevWindows[wid]?.lastFocusedAt ?? 0
            )
            cgDiscoveryOrder.append(wid)
        }

        // 4. Preserve MRU order for existing windows, append newly discovered windows in z-order
        var nextOrder: [CGWindowID] = prevOrder.filter { discovered[$0] != nil }
        let existingSet = Set(nextOrder)
        for wid in cgDiscoveryOrder where !existingSet.contains(wid) {
            nextOrder.append(wid)
        }

        // Ensure frontmost app's focused window is at MRU index 0
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier != ownPID,
           axTrusted {
            let axApp = AXUIElementCreateApplication(frontApp.processIdentifier)
            AXUIElementSetMessagingTimeout(axApp, 0.15)
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
               let focused = focusedRef,
               let wid = PrivateAPIs.windowID(for: focused as! AXUIElement),
               discovered[wid] != nil {
                nextOrder.removeAll { $0 == wid }
                nextOrder.insert(wid, at: 0)
            }
        }

        // Commit updated state atomically
        stateLock.lock()
        windowsByID = discovered
        mruOrder = nextOrder
        for (wid, axRec) in axRecordsByID {
            axElementCache[wid] = axRec.element
        }
        // Prune dead AX elements
        axElementCache = axElementCache.filter { discovered[$0.key] != nil }
        stateLock.unlock()
    }

    private func resolveAXWindow(pid: pid_t, windowID: CGWindowID, titleHint: String) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)

        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let wins = winsRef as? [AXUIElement] else {
            return nil
        }

        for w in wins {
            if PrivateAPIs.windowID(for: w) == windowID {
                stateLock.lock()
                axElementCache[windowID] = w
                stateLock.unlock()
                return w
            }
        }

        // Fallback match by exact title
        if !titleHint.isEmpty {
            for w in wins {
                var titleRef: CFTypeRef?
                AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &titleRef)
                if (titleRef as? String) == titleHint {
                    return w
                }
            }
        }
        return wins.first
    }

    private func iconForApp(_ app: NSRunningApplication) -> NSImage? {
        let pid = app.processIdentifier
        stateLock.lock()
        if let cached = appIconCache[pid] {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()

        let icon = app.icon
        if let icon {
            stateLock.lock()
            appIconCache[pid] = icon
            stateLock.unlock()
        }
        return icon
    }
}
