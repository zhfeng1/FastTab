import AppKit
import ApplicationServices

/// Coordinates tab discovery, MRU ordering, activation, and closing for Chrome, ego-lite, and JetBrains IDEs.
final class TabProviderManager {
    private let browserProvider = ChromiumAppleScriptTabProvider()
    private let jetBrainsProvider = JetBrainsAXTabProvider()

    private let mruLock = NSLock()
    /// Keyed by "bundleID:windowKey" -> ordered list of tab keys (most recent first)
    private var tabMRUByWindow: [String: [String]] = [:]

    private let warmQueue = DispatchQueue(label: "com.fasttab.tab-warmer", qos: .utility)
    private var warmTimer: DispatchSourceTimer?

    init() {
        startBackgroundWarmup()
    }

    deinit {
        warmTimer?.cancel()
    }

    func invalidateAllCaches() {
        browserProvider.invalidateCache()
        jetBrainsProvider.invalidateCache()
    }

    /// Returns whether the bundle ID is a dedicated tab-switching target.
    func isSupportedTabApp(bundleIdentifier: String) -> Bool {
        browserProvider.supports(bundleIdentifier: bundleIdentifier) ||
        jetBrainsProvider.supports(bundleIdentifier: bundleIdentifier)
    }

    /// Fetches tabs for the frontmost window of the given app, sorted by per-window MRU.
    /// Uses hot cache when fresh for <5ms response, with synchronous fallback when cold.
    func fetchTabs(for app: NSRunningApplication, preferCache: Bool = true) -> [SwitcherItem]? {
        guard let bundleID = app.bundleIdentifier else { return nil }
        let appName = app.localizedName ?? bundleID

        if browserProvider.supports(bundleIdentifier: bundleID) {
            guard let snapshot = browserProvider.fetchFrontWindowTabs(
                bundleID: bundleID,
                appName: appName,
                icon: app.icon,
                preferCache: preferCache
            ), !snapshot.items.isEmpty else {
                return nil
            }
            return applyMRU(
                items: snapshot.items,
                windowKey: "\(bundleID):front",
                activeID: snapshot.activeItemID
            )
        }

        if jetBrainsProvider.supports(bundleIdentifier: bundleID) {
            guard let snapshot = jetBrainsProvider.fetchFocusedWindowTabs(
                app: app,
                preferCache: preferCache
            ), !snapshot.items.isEmpty else {
                return nil
            }
            return applyMRU(
                items: snapshot.items,
                windowKey: "\(bundleID):\(snapshot.windowID)",
                activeID: snapshot.activeItemID
            )
        }

        return nil
    }

    /// Refreshes the cache asynchronously for the current frontmost app.
    func refreshCacheAsync(for app: NSRunningApplication, completion: (([SwitcherItem]?) -> Void)? = nil) {
        warmQueue.async { [weak self] in
            guard let self else { return }
            let fresh = self.fetchTabs(for: app, preferCache: false)
            if let completion {
                DispatchQueue.main.async {
                    completion(fresh)
                }
            }
        }
    }

    /// Activates the chosen tab item and updates MRU history.
    func activate(item: SwitcherItem, windowTracker: WindowTracker) {
        switch item.payload {
        case .tab(let backend):
            switch backend {
            case .chromiumAppleScript(_, let bundleID, let windowIndex, let tabIndex, _):
                recordMRUSelection(windowKey: "\(bundleID):front", itemID: item.id)
                browserProvider.activateTab(bundleID: bundleID, windowIndex: windowIndex, tabIndex: tabIndex)
            case .jetBrainsAX(let pid, let element):
                if let app = NSRunningApplication(processIdentifier: pid), let bid = app.bundleIdentifier {
                    let wid = jetBrainsProvider.cachedFocusedWindowID(for: pid)
                    recordMRUSelection(windowKey: "\(bid):\(wid)", itemID: item.id)
                }
                jetBrainsProvider.activateTab(pid: pid, element: element)
            case .fallbackWindow(let win):
                windowTracker.focus(window: win)
            }
        case .window(let win):
            windowTracker.focus(window: win)
        }
    }

    /// Closes the chosen tab item.
    func close(item: SwitcherItem, windowTracker: WindowTracker) {
        switch item.payload {
        case .tab(let backend):
            switch backend {
            case .chromiumAppleScript(_, let bundleID, let windowIndex, let tabIndex, _):
                browserProvider.closeTab(bundleID: bundleID, windowIndex: windowIndex, tabIndex: tabIndex)
            case .jetBrainsAX(_, let element):
                jetBrainsProvider.closeTab(element: element)
            case .fallbackWindow(let win):
                windowTracker.close(window: win)
            }
        case .window(let win):
            windowTracker.close(window: win)
        }
    }

    /// Produces a compact diagnostic report for the frontmost application's tab accessibility/scripting state.
    func diagnoseFrontmostApp() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return "未检测到前台应用"
        }
        let bid = app.bundleIdentifier ?? "(unknown)"
        let name = app.localizedName ?? "(unknown)"
        var lines: [String] = [
            "Frontmost App: \(name) (\(bid)) pid=\(app.processIdentifier)",
            "AXIsProcessTrusted: \(AXIsProcessTrusted())"
        ]

        if browserProvider.supports(bundleIdentifier: bid) {
            let start = CFAbsoluteTimeGetCurrent()
            let snap = browserProvider.fetchFrontWindowTabs(bundleID: bid, appName: name, icon: nil, preferCache: false)
            let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            lines.append("Provider: ChromiumAppleScript (\(ms)ms)")
            if let snap {
                lines.append("Tabs count: \(snap.items.count), activeID: \(snap.activeItemID ?? "nil")")
                for item in snap.items.prefix(8) {
                    lines.append("  [\(item.isCurrent ? "*" : " ")] \(item.title) — \(item.subtitle)")
                }
            } else {
                lines.append("Result: nil (请检查系统设置 -> 隐私与安全性 -> 自动化 权限)")
            }
        } else if jetBrainsProvider.supports(bundleIdentifier: bid) {
            let start = CFAbsoluteTimeGetCurrent()
            let diag = jetBrainsProvider.diagnose(app: app)
            let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            lines.append("Provider: JetBrainsAX (\(ms)ms)")
            lines.append(diag)
        } else {
            lines.append("Provider: Fallback (SameAppWindows)")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - MRU & Background Warmup

    private func startBackgroundWarmup() {
        let timer = DispatchSource.makeTimerSource(queue: warmQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.5, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in
            guard let self,
                  let frontApp = NSWorkspace.shared.frontmostApplication,
                  let bid = frontApp.bundleIdentifier,
                  self.isSupportedTabApp(bundleIdentifier: bid) else {
                return
            }
            _ = self.fetchTabs(for: frontApp, preferCache: false)
        }
        timer.resume()
        warmTimer = timer
    }

    private func recordMRUSelection(windowKey: String, itemID: String) {
        mruLock.lock()
        var list = tabMRUByWindow[windowKey] ?? []
        list.removeAll { $0 == itemID }
        list.insert(itemID, at: 0)
        if list.count > 120 { list = Array(list.prefix(120)) }
        tabMRUByWindow[windowKey] = list
        mruLock.unlock()
    }

    private func applyMRU(items: [SwitcherItem], windowKey: String, activeID: String?) -> [SwitcherItem] {
        mruLock.lock()
        var list = tabMRUByWindow[windowKey] ?? []
        if let activeID {
            list.removeAll { $0 == activeID }
            list.insert(activeID, at: 0)
            if list.count > 120 { list = Array(list.prefix(120)) }
            tabMRUByWindow[windowKey] = list
        }
        let rankMap = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($0.element, $0.offset) })
        mruLock.unlock()

        let indexed = items.enumerated().map { ($0.offset, $0.element) }
        let sorted = indexed.sorted { lhs, rhs in
            let rL = rankMap[lhs.1.id] ?? Int.max
            let rR = rankMap[rhs.1.id] ?? Int.max
            if rL != rR { return rL < rR }
            return lhs.0 < rhs.0
        }
        return sorted.map { $0.1 }
    }
}

// MARK: - Snapshot Container

struct TabSnapshot {
    let windowID: CGWindowID
    let items: [SwitcherItem]
    let activeItemID: String?
    let timestamp: CFAbsoluteTime
}

// MARK: - 1. Chromium / Chrome / ego-lite Provider (Fast In-Process Compiled AppleScript)

final class ChromiumAppleScriptTabProvider {
    private let supportedBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "com.citrolabs.ego.lite",
        "com.citrolabs.ego",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi",
        "company.thebrowser.Browser"
    ]

    /// Dedicated serial queue for NSAppleScript (avoids spawning osascript subprocesses while remaining thread-safe).
    private let scriptQueue = DispatchQueue(label: "com.fasttab.applescript", qos: .userInteractive)
    private var compiledFetchScripts: [String: NSAppleScript] = [:]

    private let cacheLock = NSLock()
    private var snapshotCache: [String: TabSnapshot] = [:]
    private let cacheTTL: CFAbsoluteTime = 2.5

    func invalidateCache() {
        cacheLock.lock()
        snapshotCache.removeAll()
        cacheLock.unlock()
    }

    func supports(bundleIdentifier: String) -> Bool {
        supportedBundleIDs.contains(bundleIdentifier)
    }

    func fetchFrontWindowTabs(
        bundleID: String,
        appName: String,
        icon: NSImage?,
        preferCache: Bool
    ) -> TabSnapshot? {
        if preferCache {
            cacheLock.lock()
            let cached = snapshotCache[bundleID]
            cacheLock.unlock()
            if let cached, (CFAbsoluteTimeGetCurrent() - cached.timestamp) < cacheTTL {
                return cached
            }
        }

        let snapshot: TabSnapshot? = scriptQueue.sync {
            let script = getOrCompileFetchScript(bundleID: bundleID)
            var errInfo: NSDictionary?
            let result = script.executeAndReturnError(&errInfo)
            guard errInfo == nil, result.numberOfItems >= 3 else {
                return nil
            }

            let activeIdx = Int(result.atIndex(1)?.int32Value ?? 0)
            guard let titlesDesc = result.atIndex(2),
                  let urlsDesc = result.atIndex(3) else {
                return nil
            }

            let count = min(titlesDesc.numberOfItems, urlsDesc.numberOfItems)
            if count <= 0 { return nil }

            var items: [SwitcherItem] = []
            items.reserveCapacity(count)
            var activeID: String?

            for i in 1...count {
                let rawTitle = titlesDesc.atIndex(i)?.stringValue ?? ""
                let rawURL = urlsDesc.atIndex(i)?.stringValue ?? ""
                let host = extractHost(from: rawURL)
                let title = rawTitle.isEmpty ? (host.isEmpty ? "标签页 \(i)" : host) : rawTitle
                let isCurrent = (i == activeIdx)
                // Stable ID per tab using URL + index fallback so MRU survives minor title changes
                let itemID = rawURL.isEmpty ? "\(bundleID):tab:\(i)" : "\(bundleID):\(rawURL)#\(i)"
                if isCurrent { activeID = itemID }

                let item = SwitcherItem(
                    id: itemID,
                    title: title,
                    subtitle: host.isEmpty ? appName : host,
                    icon: icon,
                    isCurrent: isCurrent,
                    isMinimized: false,
                    badge: "#\(i)",
                    payload: .tab(.chromiumAppleScript(
                        appName: appName,
                        bundleIdentifier: bundleID,
                        windowIndex: 1,
                        tabIndex: i,
                        url: rawURL
                    ))
                )
                items.append(item)
            }

            return TabSnapshot(
                windowID: 0,
                items: items,
                activeItemID: activeID,
                timestamp: CFAbsoluteTimeGetCurrent()
            )
        }

        if let snapshot {
            cacheLock.lock()
            snapshotCache[bundleID] = snapshot
            cacheLock.unlock()
        }
        return snapshot
    }

    func activateTab(bundleID: String, windowIndex: Int, tabIndex: Int) {
        scriptQueue.async { [weak self] in
            let source = """
            tell application id "\(bundleID)"
                if (count of windows) >= \(windowIndex) then
                    set active tab index of window \(windowIndex) to \(tabIndex)
                end if
            end tell
            """
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
            // Invalidate cache so next press reflects the newly active tab
            self?.cacheLock.lock()
            self?.snapshotCache.removeValue(forKey: bundleID)
            self?.cacheLock.unlock()
        }
    }

    func closeTab(bundleID: String, windowIndex: Int, tabIndex: Int) {
        scriptQueue.async { [weak self] in
            let source = """
            tell application id "\(bundleID)"
                if (count of windows) >= \(windowIndex) then
                    close tab \(tabIndex) of window \(windowIndex)
                end if
            end tell
            """
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
            self?.cacheLock.lock()
            self?.snapshotCache.removeValue(forKey: bundleID)
            self?.cacheLock.unlock()
        }
    }

    private func getOrCompileFetchScript(bundleID: String) -> NSAppleScript {
        if let existing = compiledFetchScripts[bundleID] {
            return existing
        }
        let source = """
        tell application id "\(bundleID)"
            if (count of windows) is 0 then return {0, {}, {}}
            set w to front window
            set activeIdx to active tab index of w
            set tabTitles to title of every tab of w
            set tabURLs to URL of every tab of w
            return {activeIdx, tabTitles, tabURLs}
        end tell
        """
        let script = NSAppleScript(source: source)!
        script.compileAndReturnError(nil)
        compiledFetchScripts[bundleID] = script
        return script
    }

    private func extractHost(from urlString: String) -> String {
        guard let url = URL(string: urlString) else { return "" }
        if url.scheme == "file" {
            return "本地文件 · \(url.lastPathComponent)"
        }
        if let host = url.host, !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return url.scheme ?? ""
    }
}

// MARK: - 2. IntelliJ IDEA & JetBrains IDEs Provider (Plugin-Free Accessibility Tree)

final class JetBrainsAXTabProvider {
    private let cacheLock = NSLock()
    private var snapshotCache: [pid_t: TabSnapshot] = [:]
    private var focusedWindowIDByPID: [pid_t: CGWindowID] = [:]
    private let cacheTTL: CFAbsoluteTime = 1.8

    func invalidateCache() {
        cacheLock.lock()
        snapshotCache.removeAll()
        cacheLock.unlock()
    }

    func supports(bundleIdentifier: String) -> Bool {
        bundleIdentifier.hasPrefix("com.jetbrains.")
    }

    func cachedFocusedWindowID(for pid: pid_t) -> CGWindowID {
        cacheLock.lock()
        let wid = focusedWindowIDByPID[pid] ?? 0
        cacheLock.unlock()
        return wid
    }

    func fetchFocusedWindowTabs(app: NSRunningApplication, preferCache: Bool) -> TabSnapshot? {
        guard AXIsProcessTrusted() else { return nil }
        let pid = app.processIdentifier

        if preferCache {
            cacheLock.lock()
            let cached = snapshotCache[pid]
            cacheLock.unlock()
            if let cached, (CFAbsoluteTimeGetCurrent() - cached.timestamp) < cacheTTL {
                return cached
            }
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)

        guard let focusedWindow = resolveFocusedWindow(axApp: axApp) else {
            return nil
        }

        let wid = PrivateAPIs.windowID(for: focusedWindow) ?? 0
        let windowTitle = axString(focusedWindow, kAXTitleAttribute) ?? ""

        // First scan without forcing AXEnhancedUserInterface
        var groups = scanTabGroups(in: focusedWindow)
        if groups.isEmpty {
            // JetBrains JBR sometimes activates full Swing AX bridge lazily when AXManualAccessibility is set
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            groups = scanTabGroups(in: focusedWindow)
        }

        guard let chosenGroup = pickEditorTabGroup(from: groups, windowTitle: windowTitle),
              !chosenGroup.tabs.isEmpty else {
            return nil
        }

        let appName = app.localizedName ?? "IntelliJ IDEA"
        let icon = app.icon
        var activeID: String?
        var items: [SwitcherItem] = []

        for (idx, tab) in chosenGroup.tabs.enumerated() {
            let itemID = "jb:\(wid):\(tab.title)#\(idx)"
            if tab.isSelected {
                activeID = itemID
            }
            let subtitle = tab.help.isEmpty ? appName : tab.help
            items.append(SwitcherItem(
                id: itemID,
                title: tab.title,
                subtitle: subtitle,
                icon: icon,
                isCurrent: tab.isSelected,
                isMinimized: false,
                badge: fileExtensionBadge(for: tab.title),
                payload: .tab(.jetBrainsAX(pid: pid, element: tab.element))
            ))
        }

        let snapshot = TabSnapshot(
            windowID: wid,
            items: items,
            activeItemID: activeID,
            timestamp: CFAbsoluteTimeGetCurrent()
        )

        cacheLock.lock()
        snapshotCache[pid] = snapshot
        focusedWindowIDByPID[pid] = wid
        cacheLock.unlock()

        return snapshot
    }

    func activateTab(pid: pid_t, element: AXUIElement) {
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let err = AXUIElementPerformAction(element, kAXPressAction as CFString)
            if err != .success {
                AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, kCFBooleanTrue)
                AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, 1 as CFNumber)
            }
            self?.cacheLock.lock()
            self?.snapshotCache.removeValue(forKey: pid)
            self?.cacheLock.unlock()
        }
    }

    func closeTab(element: AXUIElement) {
        DispatchQueue.global(qos: .userInteractive).async {
            // Try pressing an embedded close button inside the tab first
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    let role = self.axString(child, kAXRoleAttribute) ?? ""
                    let desc = (self.axString(child, kAXDescriptionAttribute) ?? "").lowercased()
                    let title = (self.axString(child, kAXTitleAttribute) ?? "").lowercased()
                    if role == kAXButtonRole && (desc.contains("close") || desc.contains("关闭") || title.contains("close") || children.count == 1) {
                        AXUIElementPerformAction(child, kAXPressAction as CFString)
                        return
                    }
                }
            }
            // Fallback: focus the tab then send Cmd+W
            AXUIElementPerformAction(element, kAXPressAction as CFString)
            usleep(40_000)
            self.postCommandW()
        }
    }

    func diagnose(app: NSRunningApplication) -> String {
        guard AXIsProcessTrusted() else {
            return "无辅助功能权限"
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        guard let win = resolveFocusedWindow(axApp: axApp) else {
            return "未获取到 focusedWindow"
        }
        let winTitle = axString(win, kAXTitleAttribute) ?? ""
        var groups = scanTabGroups(in: win)
        if groups.isEmpty {
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            groups = scanTabGroups(in: win)
        }
        var out: [String] = [
            "Window title: \(winTitle)",
            "Found TabGroups: \(groups.count)"
        ]
        for (i, g) in groups.enumerated() {
            let names = g.tabs.prefix(6).map { ($0.isSelected ? "*" : "") + $0.title }.joined(separator: ", ")
            out.append("  Group \(i) (y=\(Int(g.originY)), w=\(Int(g.width)), count=\(g.tabs.count)): \(names)")
        }
        return out.joined(separator: "\n")
    }

    // MARK: - AX Scanning Helpers

    private struct RawTab {
        let title: String
        let help: String
        let isSelected: Bool
        let element: AXUIElement
    }

    private struct RawTabGroup {
        let tabs: [RawTab]
        let originY: CGFloat
        let width: CGFloat
    }

    private func resolveFocusedWindow(axApp: AXUIElement) -> AXUIElement? {
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
           let winRef {
            return (winRef as! AXUIElement)
        }
        if AXUIElementCopyAttributeValue(axApp, kAXMainWindowAttribute as CFString, &winRef) == .success,
           let winRef {
            return (winRef as! AXUIElement)
        }
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winRef) == .success,
           let wins = winRef as? [AXUIElement] {
            return wins.first
        }
        return nil
    }

    private func scanTabGroups(in root: AXUIElement) -> [RawTabGroup] {
        var results: [RawTabGroup] = []
        var visited = 0
        let maxNodes = 700
        let maxDepth = 15

        // Prune heavy text/tree subtrees so IDEA scanning finishes in milliseconds
        let skipRoles: Set<String> = [
            "AXTextArea", "AXTextField", "AXOutline", "AXTable", "AXList",
            "AXWebArea", "AXMenuBar", "AXMenu", "AXScrollBar", "AXStaticText", "AXImage"
        ]

        func walk(_ el: AXUIElement, depth: Int) {
            if depth > maxDepth || visited >= maxNodes { return }
            visited += 1

            let role = axString(el, kAXRoleAttribute) ?? ""
            if skipRoles.contains(role) { return }

            if role == kAXTabGroupRole {
                let tabs = extractTabs(fromTabGroup: el)
                if !tabs.isEmpty {
                    let frame = axFrame(el)
                    results.append(RawTabGroup(tabs: tabs, originY: frame.origin.y, width: frame.size.width))
                }
                // Still inspect children only if nested split editors exist, but skip direct radio button leaves
            }

            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement] else {
                return
            }

            // Also detect JetBrains custom tab bars exposed as AXGroup containing AXRadioButton/AXTabButton children
            if role == kAXGroupRole || role == "AXToolbar" {
                let directTabs = extractDirectTabButtons(from: children)
                if directTabs.count >= 2 {
                    let frame = axFrame(el)
                    results.append(RawTabGroup(tabs: directTabs, originY: frame.origin.y, width: frame.size.width))
                    return
                }
            }

            for child in children.prefix(80) {
                walk(child, depth: depth + 1)
            }
        }

        walk(root, depth: 0)
        return results
    }

    private func extractTabs(fromTabGroup group: AXUIElement) -> [RawTab] {
        // First try kAXTabsAttribute (standard macOS AXTabGroup attribute)
        var tabsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(group, kAXTabsAttribute as CFString, &tabsRef) == .success,
           let tabElements = tabsRef as? [AXUIElement], !tabElements.isEmpty {
            return tabElements.compactMap(parseTabElement)
        }
        // Fallback: inspect direct children for AXRadioButton / AXTabButton
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(group, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            return extractDirectTabButtons(from: children)
        }
        return []
    }

    private func extractDirectTabButtons(from elements: [AXUIElement]) -> [RawTab] {
        var tabs: [RawTab] = []
        for el in elements {
            let role = axString(el, kAXRoleAttribute) ?? ""
            let subrole = axString(el, kAXSubroleAttribute) ?? ""
            if role == kAXRadioButtonRole || subrole == "AXTabButton" {
                if let parsed = parseTabElement(el) {
                    tabs.append(parsed)
                }
            }
        }
        return tabs
    }

    private func parseTabElement(_ el: AXUIElement) -> RawTab? {
        let title = (axString(el, kAXTitleAttribute) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = (axString(el, kAXDescriptionAttribute) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let help = (axString(el, kAXHelpAttribute) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let displayTitle = !title.isEmpty ? title : desc
        if displayTitle.isEmpty { return nil }

        var isSelected = false
        var valRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &valRef) == .success {
            if let num = valRef as? NSNumber {
                isSelected = num.intValue == 1
            } else if let boolVal = valRef as? Bool {
                isSelected = boolVal
            }
        }
        if !isSelected {
            var selRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXSelectedAttribute as CFString, &selRef) == .success,
               let b = selRef as? Bool {
                isSelected = b
            }
        }

        return RawTab(title: displayTitle, help: help, isSelected: isSelected, element: el)
    }

    /// Chooses the main editor tab group over bottom tool-window tabs (Terminal/Run/Git).
    private func pickEditorTabGroup(from groups: [RawTabGroup], windowTitle: String) -> RawTabGroup? {
        guard !groups.isEmpty else { return nil }
        if groups.count == 1 { return groups[0] }

        return groups.max { a, b in
            scoreGroup(a, windowTitle: windowTitle) < scoreGroup(b, windowTitle: windowTitle)
        }
    }

    private func scoreGroup(_ group: RawTabGroup, windowTitle: String) -> Int {
        var score = 0
        // Strong signal: active tab's title appears in IDEA's window title (e.g. "my-repo – Main.java")
        if !windowTitle.isEmpty {
            for tab in group.tabs where tab.isSelected {
                if windowTitle.contains(tab.title) {
                    score += 100
                }
            }
        }
        // File extension signal (editor tabs typically have extensions like .java, .kt, .swift, .ts, .xml, .md)
        let fileLikeCount = group.tabs.filter { $0.title.contains(".") }.count
        score += fileLikeCount * 12
        score += min(group.tabs.count, 15) * 4
        // Wider horizontal strips are more likely editor tabs than side panels
        if group.width > 350 { score += 15 }
        return score
    }

    private func fileExtensionBadge(for filename: String) -> String? {
        let ext = (filename as NSString).pathExtension.uppercased()
        guard !ext.isEmpty, ext.count <= 5 else { return nil }
        return ext
    }

    private func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private func axFrame(_ el: AXUIElement) -> CGRect {
        var pos = CGPoint.zero
        var size = CGSize.zero
        var posRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
           let posRef {
            AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
        }
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let sizeRef {
            AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        }
        return CGRect(origin: pos, size: size)
    }

    private func postCommandW() {
        let src = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: src, virtualKey: 13, keyDown: true)
        keyDown?.flags = .maskCommand
        let keyUp = CGEvent(keyboardEventSource: src, virtualKey: 13, keyDown: false)
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }
}
