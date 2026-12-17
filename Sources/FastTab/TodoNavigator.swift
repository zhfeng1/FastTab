import AppKit
import ApplicationServices

/// Captures "where am I right now" as a TodoAnchor, and jumps back to an anchor later.
///
/// Supported contexts:
/// - Chromium browsers / Safari: active tab URL (AppleScript), jump back by URL match (reopen if closed)
/// - JetBrains IDEs / native NSWindow tab bars: focused window + active tab title (AX)
/// - Claude desktop app (Electron): conversation URL read from the AXWebArea, jump back via sidebar link / deep link
/// - Anything else: the focused window
final class TodoNavigator {
    static let claudeBundleIDs: Set<String> = [
        "com.anthropic.claudefordesktop"
    ]

    private let chromiumBundleIDs: Set<String> = [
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
    private let safariBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview"
    ]

    private let windowTracker: WindowTracker
    private let tabProviderManager: TabProviderManager
    /// Serial queue for AppleScript and AX tree walks (never blocks the main thread / event tap).
    private let workQueue = DispatchQueue(label: "com.fasttab.todo-navigator", qos: .userInitiated)
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    init(windowTracker: WindowTracker, tabProviderManager: TabProviderManager) {
        self.windowTracker = windowTracker
        self.tabProviderManager = tabProviderManager
    }

    static func isClaudeApp(bundleIdentifier: String, appName: String?) -> Bool {
        claudeBundleIDs.contains(bundleIdentifier) || (bundleIdentifier.hasPrefix("com.anthropic.") && appName == "Claude")
    }

    // MARK: - Capture

    /// Captures the frontmost app's current context asynchronously; completion runs on main.
    func captureCurrentContext(of app: NSRunningApplication?, completion: @escaping (TodoAnchor?) -> Void) {
        guard let app,
              app.processIdentifier != ownPID,
              let bundleID = app.bundleIdentifier else {
            completion(nil)
            return
        }
        let appName = app.localizedName ?? bundleID
        let frontWindow = windowTracker.cachedWindows(forPID: app.processIdentifier).first

        workQueue.async { [weak self] in
            guard let self else { return }
            let t0 = CFAbsoluteTimeGetCurrent()
            let anchor = self.capture(app: app, bundleID: bundleID, appName: appName, frontWindow: frontWindow)
            let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            FastLog.info("Todo capture: kind=\(anchor.kind.rawValue) app=\(appName) codexThread=\(anchor.codexThreadID != nil) (\(ms)ms)")
            DispatchQueue.main.async {
                completion(anchor)
            }
        }
    }

    private func capture(app: NSRunningApplication, bundleID: String, appName: String, frontWindow: WindowInfo?) -> TodoAnchor {
        var anchor = TodoAnchor(
            kind: .window,
            bundleIdentifier: bundleID,
            appName: appName,
            windowID: frontWindow?.windowID ?? 0,
            windowTitle: frontWindow?.title ?? "",
            tabTitle: nil,
            url: nil
        )

        if bundleID == CodexThreadIndex.bundleIdentifier {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            if let window = focusedWindow(axApp: axApp) {
                anchor.windowTitle = axString(window, kAXTitleAttribute) ?? anchor.windowTitle
                anchor.windowID = PrivateAPIs.windowID(for: window) ?? anchor.windowID
            }
            if let title = anchor.codexTitle {
                anchor.codexThreadID = CodexThreadIndex().uniqueID(for: title)
            }
            return anchor
        }

        if chromiumBundleIDs.contains(bundleID) || safariBundleIDs.contains(bundleID) {
            let isSafari = safariBundleIDs.contains(bundleID)
            let tabRef = isSafari ? "current tab of front window" : "active tab of front window"
            let source = """
            tell application id "\(bundleID)"
                if (count of windows) is 0 then return {"", ""}
                return {URL of \(tabRef), \(isSafari ? "name" : "title") of \(tabRef)}
            end tell
            """
            if let result = runAppleScript(source), result.numberOfItems >= 2 {
                let url = result.atIndex(1)?.stringValue ?? ""
                let title = result.atIndex(2)?.stringValue ?? ""
                if !url.isEmpty {
                    anchor.kind = .browserTab
                    anchor.url = url
                    anchor.tabTitle = title.isEmpty ? nil : title
                }
            }
            return anchor
        }

        if TodoNavigator.isClaudeApp(bundleIdentifier: bundleID, appName: appName) {
            anchor.kind = .claudeConversation
            if let web = readClaudeWebArea(pid: app.processIdentifier) {
                anchor.url = web.url
                anchor.tabTitle = web.title.map { self.cleanClaudeTitle($0) }
            }
            if anchor.tabTitle == nil || anchor.tabTitle?.isEmpty == true {
                let wt = cleanClaudeTitle(anchor.windowTitle)
                anchor.tabTitle = wt.isEmpty || wt == "Claude" ? nil : wt
            }
            return anchor
        }

        if tabProviderManager.isSupportedTabApp(bundleIdentifier: bundleID),
           let tabs = tabProviderManager.fetchTabs(for: app, preferCache: false),
           let current = tabs.first(where: { $0.isCurrent }) {
            anchor.kind = .editorTab
            anchor.tabTitle = current.title
            if let wid = TodoNavigator.windowID(of: current), wid != 0 {
                anchor.windowID = wid
            }
        }
        return anchor
    }

    // MARK: - Jump back

    /// Brings the anchor's context to the front. Safe to call from main.
    func jump(to anchor: TodoAnchor) {
        if anchor.bundleIdentifier == CodexThreadIndex.bundleIdentifier, let id = anchor.codexThreadID {
            openCodexThread(id)
            return
        }
        FastLog.info("Todo jump: kind=\(anchor.kind.rawValue) app=\(anchor.appName)")
        switch anchor.kind {
        case .browserTab:
            jumpToBrowserTab(anchor)
        case .claudeConversation:
            jumpToClaudeConversation(anchor)
        case .editorTab:
            focusWindow(for: anchor)
            jumpToEditorTab(anchor)
        case .window:
            focusWindow(for: anchor)
        }
    }

    private func openCodexThread(_ id: UUID) {
        let bundleID = CodexThreadIndex.bundleIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        guard let appURL = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let link = URL(string: "codex://threads/\(id.uuidString.lowercased())") else {
            FastLog.info("Todo jump(codex): app unavailable")
            NSSound.beep()
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([link], withApplicationAt: appURL, configuration: config) { _, error in
            if let error {
                FastLog.info("Todo jump(codex): open failed, code=\((error as NSError).code)")
                DispatchQueue.main.async { NSSound.beep() }
            } else {
                FastLog.info("Todo jump(codex): thread link opened")
            }
        }
    }

    private func jumpToBrowserTab(_ anchor: TodoAnchor) {
        guard let url = anchor.url, !url.isEmpty else {
            focusWindow(for: anchor)
            return
        }
        let bundleID = anchor.bundleIdentifier
        let isSafari = safariBundleIDs.contains(bundleID)
        let escapedURL = appleScriptEscape(url)

        workQueue.async { [weak self] in
            guard let self else { return }
            let isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
            if isRunning {
                let selectLine = isSafari
                    ? "set current tab of window w to tab t of window w"
                    : "set active tab index of window w to t"
                let source = """
                tell application id "\(bundleID)"
                    repeat with w from 1 to (count of windows)
                        set tabURLs to URL of every tab of window w
                        repeat with t from 1 to (count of tabURLs)
                            if (item t of tabURLs as text) is "\(escapedURL)" then
                                \(selectLine)
                                set index of window w to 1
                                activate
                                return true
                            end if
                        end repeat
                    end repeat
                    return false
                end tell
                """
                if let result = self.runAppleScript(source), result.booleanValue {
                    return
                }
            }

            // Tab was closed (or browser not running): reopen the URL in the same browser
            FastLog.info("Todo jump: tab not found, reopening \(url)")
            DispatchQueue.main.async {
                guard let target = URL(string: url) else { return }
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                    NSWorkspace.shared.open([target], withApplicationAt: appURL, configuration: config, completionHandler: nil)
                } else {
                    NSWorkspace.shared.open(target)
                }
            }
        }
    }

    private func jumpToEditorTab(_ anchor: TodoAnchor) {
        guard let tabTitle = anchor.tabTitle, !tabTitle.isEmpty else { return }
        // Give the window focus a moment to land so the AX "focused window" is the target window
        workQueue.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self,
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: anchor.bundleIdentifier).first,
                  let tabs = self.tabProviderManager.fetchTabs(for: app, preferCache: false) else {
                return
            }
            let sameTitle = tabs.filter { $0.title == tabTitle }
            let match = sameTitle.first(where: { TodoNavigator.windowID(of: $0) == anchor.windowID }) ?? sameTitle.first
            guard let match else {
                FastLog.info("Todo jump: editor tab '\(tabTitle)' not found")
                return
            }
            if match.isCurrent { return }
            DispatchQueue.main.async {
                self.tabProviderManager.activate(item: match, windowTracker: self.windowTracker)
            }
        }
    }

    private func jumpToClaudeConversation(_ anchor: TodoAnchor) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: anchor.bundleIdentifier).first
        let chatID = anchor.claudeChatID

        if running == nil {
            // Not running: deep link launches the app (and opens the conversation if supported), otherwise just launch
            if let chatID, openClaudeDeepLink(chatID: chatID) { return }
            launchApp(bundleID: anchor.bundleIdentifier)
            return
        }

        focusWindow(for: anchor)
        guard let app = running, let chatID else { return }

        workQueue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            let pid = app.processIdentifier

            // 1. Already showing this conversation
            if let current = self.readClaudeWebArea(pid: pid)?.url,
               TodoAnchor.claudeChatID(fromURL: current) == chatID {
                FastLog.info("Todo jump(claude): already on chat \(chatID)")
                return
            }

            // 2. Click the matching conversation link in the sidebar (recents)
            if self.pressClaudeConversationLink(pid: pid, chatID: chatID) {
                FastLog.info("Todo jump(claude): pressed sidebar link for \(chatID)")
                return
            }

            // 3. Fall back to the app's URL scheme
            DispatchQueue.main.async {
                let ok = self.openClaudeDeepLink(chatID: chatID)
                FastLog.info("Todo jump(claude): sidebar link not found, deep link opened=\(ok) for \(chatID)")
            }
        }
    }

    @discardableResult
    private func openClaudeDeepLink(chatID: String) -> Bool {
        guard let url = URL(string: "claude://claude.ai/chat/\(chatID)"),
              NSWorkspace.shared.urlForApplication(toOpen: url) != nil else {
            return false
        }
        return NSWorkspace.shared.open(url)
    }

    private func focusWindow(for anchor: TodoAnchor) {
        let windows = windowTracker.cachedWindows()
        let target = windows.first(where: { anchor.windowID != 0 && $0.windowID == anchor.windowID })
            ?? windows.first(where: { $0.bundleIdentifier == anchor.bundleIdentifier && !anchor.windowTitle.isEmpty && $0.title == anchor.windowTitle })
            ?? windows.first(where: { $0.bundleIdentifier == anchor.bundleIdentifier })

        if let target {
            windowTracker.focus(window: target)
            return
        }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: anchor.bundleIdentifier).first {
            running.unhide()
            running.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            return
        }
        launchApp(bundleID: anchor.bundleIdentifier)
    }

    private func launchApp(bundleID: String) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
    }

    // MARK: - Claude desktop (Electron) AX helpers

    /// Reads the claude.ai web content's URL and document title from the focused Claude window.
    func readClaudeWebArea(pid: pid_t) -> (url: String?, title: String?)? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        // Electron only builds its accessibility tree on request
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        for attempt in 0..<2 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.35) }
            guard let window = focusedWindow(axApp: axApp) else { continue }
            let areas = findElements(in: window, maxNodes: 1500, descendIntoWebAreas: false) { role, _ in
                role == "AXWebArea"
            }
            let parsed: [(url: String?, title: String?)] = areas.map { (axURL($0), axString($0, kAXTitleAttribute)) }
            if let best = parsed.first(where: { $0.url?.contains("claude.ai") == true }) ?? parsed.first(where: { $0.url != nil }) {
                return best
            }
        }
        return nil
    }

    /// Finds an AXLink pointing at /chat/<chatID> in the focused Claude window and presses it.
    private func pressClaudeConversationLink(pid: pid_t, chatID: String) -> Bool {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let window = focusedWindow(axApp: axApp) else { return false }

        let needle = "/chat/\(chatID)"
        let links = findElements(in: window, maxNodes: 8000, descendIntoWebAreas: true, stopAfterFirst: true) { role, el in
            role == "AXLink" && (self.axURL(el)?.contains(needle) ?? false)
        }
        guard let link = links.first else { return false }
        return AXUIElementPerformAction(link, kAXPressAction as CFString) == .success
    }

    /// Human-readable report for the "diagnose frontmost app" menu, to verify Claude desktop support.
    func diagnoseClaude(app: NSRunningApplication) -> String {
        var lines: [String] = ["Provider: ClaudeDesktop (Todo anchor)"]
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.35)

        guard let window = focusedWindow(axApp: axApp) else {
            lines.append("Focused window: nil")
            return lines.joined(separator: "\n")
        }
        lines.append("Window title: \(axString(window, kAXTitleAttribute) ?? "nil")")

        let areas = findElements(in: window, maxNodes: 1500, descendIntoWebAreas: false) { role, _ in role == "AXWebArea" }
        lines.append("AXWebArea count: \(areas.count)")
        for area in areas.prefix(4) {
            lines.append("  url=\(axURL(area) ?? "nil") title=\(axString(area, kAXTitleAttribute) ?? "nil")")
        }

        let chatLinks = findElements(in: window, maxNodes: 8000, descendIntoWebAreas: true) { role, el in
            role == "AXLink" && (self.axURL(el)?.contains("/chat/") ?? false)
        }
        lines.append("Sidebar /chat/ links: \(chatLinks.count)")
        for link in chatLinks.prefix(5) {
            let title = axString(link, kAXTitleAttribute) ?? axString(link, kAXDescriptionAttribute) ?? ""
            lines.append("  \(axURL(link) ?? "nil") \(title)")
        }

        if let probe = URL(string: "claude://claude.ai/chat/probe") {
            let handler = NSWorkspace.shared.urlForApplication(toOpen: probe)
            lines.append("claude:// handler: \(handler?.path ?? "none")")
        }
        return lines.joined(separator: "\n")
    }

    private func cleanClaudeTitle(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" - Claude", " – Claude", " | Claude"] where t.hasSuffix(suffix) {
            t = String(t.dropLast(suffix.count))
        }
        return t
    }

    // MARK: - Generic AX helpers

    private func focusedWindow(axApp: AXUIElement) -> AXUIElement? {
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &ref) == .success, let ref {
            return (ref as! AXUIElement)
        }
        if AXUIElementCopyAttributeValue(axApp, kAXMainWindowAttribute as CFString, &ref) == .success, let ref {
            return (ref as! AXUIElement)
        }
        return nil
    }

    /// Breadth-first search with a node budget so huge web trees can never stall us.
    private func findElements(
        in root: AXUIElement,
        maxNodes: Int,
        descendIntoWebAreas: Bool,
        stopAfterFirst: Bool = false,
        where predicate: (String, AXUIElement) -> Bool
    ) -> [AXUIElement] {
        var queue: [AXUIElement] = [root]
        var head = 0
        var visited = 0
        var found: [AXUIElement] = []

        while head < queue.count && visited < maxNodes {
            let el = queue[head]
            head += 1
            visited += 1

            let role = axString(el, kAXRoleAttribute) ?? ""
            if predicate(role, el) {
                found.append(el)
                if stopAfterFirst { return found }
            }
            if role == "AXWebArea" && !descendIntoWebAreas { continue }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                queue.append(contentsOf: children)
            }
        }
        return found
    }

    private func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private func axURL(_ el: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXURLAttribute as CFString, &ref) == .success, let ref else { return nil }
        if let url = ref as? URL { return url.absoluteString }
        if let str = ref as? String { return str }
        return nil
    }

    // MARK: - Misc

    static func windowID(of item: SwitcherItem) -> CGWindowID? {
        guard case .tab(let backend) = item.payload else { return nil }
        switch backend {
        case .agentAX(let target):
            return target.windowID
        case .jetBrainsAX(_, let windowID, _, _):
            return windowID
        case .nativeWindowAX(_, _, let windowID, _, _):
            return windowID
        case .fallbackWindow(let win):
            return win.windowID
        case .chromiumAppleScript:
            return nil
        }
    }

    private func runAppleScript(_ source: String) -> NSAppleEventDescriptor? {
        var err: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let result = script.executeAndReturnError(&err)
        if let err {
            FastLog.info("Todo AppleScript error: \(err)")
            return nil
        }
        return result
    }

    private func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
