import AppKit
import ApplicationServices

struct AgentTabTarget {
    enum Kind: Equatable {
        case codex
        case antigravity
        case claude
    }

    let kind: Kind
    let pid: pid_t
    let windowID: CGWindowID
    let windowKey: String
    let window: AXUIElement
    let element: AXUIElement
    let identifier: String?
    let isConversation: Bool
}

final class AgentAXTabProvider {
    private static let antigravity = "com.google.antigravity"
    private let lock = NSLock()
    private var snapshots: [pid_t: TabSnapshot] = [:]
    private let actionQueue = DispatchQueue(label: "com.fasttab.agent-tabs", qos: .userInteractive)

    func supports(bundleIdentifier: String) -> Bool {
        kind(for: bundleIdentifier) != nil
    }

    private func kind(for bundleIdentifier: String, appName: String? = nil) -> AgentTabTarget.Kind? {
        if bundleIdentifier == CodexThreadIndex.bundleIdentifier { return .codex }
        if bundleIdentifier == Self.antigravity { return .antigravity }
        if TodoNavigator.isClaudeApp(bundleIdentifier: bundleIdentifier, appName: appName) { return .claude }
        return nil
    }

    func invalidateCache() {
        lock.withLock { snapshots.removeAll() }
    }

    func fetchTabs(app: NSRunningApplication, preferCache: Bool, mergeAllWindows: Bool) -> TabSnapshot? {
        guard AXIsProcessTrusted(),
              let bundleID = app.bundleIdentifier,
              let kind = kind(for: bundleID, appName: app.localizedName) else { return nil }
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.1)
        guard let focused = Self.focusedWindow(axApp) else { return nil }
        let cached = lock.withLock { snapshots[pid] }
        if cached == nil && Self.attribute(axApp, "AXManualAccessibility") as? Bool != true {
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        let focusedID = PrivateAPIs.windowID(for: focused) ?? 0
        let key = mergeAllWindows ? "\(bundleID):all" : "\(bundleID):\(focusedID)"
        if preferCache, let snapshot = cached,
           snapshot.windowKey == key, snapshot.windowID == focusedID,
           CFAbsoluteTimeGetCurrent() - snapshot.timestamp < 2.0,
           let current = snapshot.items.first(where: \.isCurrent),
           case .tab(.agentAX(let target)) = current.payload,
           Self.stillSelected(target, title: current.title) {
            return snapshot
        }

        var windows = [focused]
        if mergeAllWindows, let others = Self.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement] {
            windows += others.filter { !CFEqual($0, focused) }
        }
        let appName: String
        switch kind {
        case .codex: appName = "Codex"
        case .antigravity: appName = "Antigravity"
        case .claude: appName = "Claude"
        }
        let icon = app.icon
        var items: [SwitcherItem] = []
        var seen = Set<String>()
        let deadline = CFAbsoluteTimeGetCurrent() + (preferCache ? 0.18 : 0.5)
        for (index, window) in windows.enumerated() {
            guard CFAbsoluteTimeGetCurrent() < deadline else { break }
            if let role = Self.attribute(window, kAXSubroleAttribute) as? String,
               !role.isEmpty, role != kAXStandardWindowSubrole { continue }
            var scan = Scan(kind: kind, deadline: deadline)
            let entries = scan.entries(in: window)
            guard !entries.isEmpty else { continue }
            let windowID = index == 0 ? focusedID : (PrivateAPIs.windowID(for: window) ?? 0)
            let minimized = Self.attribute(window, kAXMinimizedAttribute) as? Bool ?? false
            let rawWindowTitle = Self.attribute(window, kAXTitleAttribute) as? String ?? ""
            let windowTitle = kind == .claude ? Self.cleanClaudeTitle(rawWindowTitle) : rawWindowTitle
            let hasSelected = entries.contains(where: \.selected)
            let counts = Dictionary(grouping: entries, by: \.title).mapValues(\.count)
            for entry in entries {
                let duplicate = counts[entry.title, default: 0] > 1
                let identity: String
                if let identifier = entry.identity {
                    identity = identifier
                } else if duplicate {
                    let nodeID = Self.attribute(entry.element, "ChromeAXNodeId") as? NSNumber
                    identity = "node:\(nodeID?.stringValue ?? String(CFHash(entry.element)))"
                } else {
                    identity = "title:\(entry.title)"
                }
                let id = entry.isConversation ? "\(bundleID):chat:\(identity)" : "\(bundleID):\(windowID):tab:\(identity)"
                guard seen.insert(id).inserted else { continue }
                let selected = entry.selected || (!hasSelected && !duplicate && entry.title == windowTitle)
                let target = AgentTabTarget(kind: kind, pid: pid, windowID: windowID, windowKey: key, window: window,
                                            element: entry.element, identifier: entry.identity, isConversation: entry.isConversation)
                items.append(SwitcherItem(
                    id: id, title: entry.title, subtitle: "\(appName) · \(entry.isConversation ? "会话" : "页签")",
                    icon: icon, isCurrent: index == 0 && selected, isMinimized: minimized,
                    badge: nil, payload: .tab(.agentAX(target))
                ))
            }
        }
        let snapshot = TabSnapshot(windowID: focusedID, windowKey: key, items: items,
                                   activeItemID: items.first(where: \.isCurrent)?.id, timestamp: CFAbsoluteTimeGetCurrent())
        lock.withLock { snapshots[pid] = snapshot }
        return items.isEmpty ? nil : snapshot
    }

    func activate(_ target: AgentTabTarget, item: SwitcherItem, mergeAllWindows: Bool) {
        actionQueue.async { [weak self] in
            guard let self, let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else { return }
            defer { self.lock.withLock { self.snapshots[target.pid] = nil } }
            if Self.press(target, title: item.title) { return }
            if let snapshot = self.fetchTabs(app: app, preferCache: false, mergeAllWindows: mergeAllWindows),
               let replacement = snapshot.items.first(where: { $0.id == item.id }),
               case .tab(.agentAX(let fresh)) = replacement.payload,
               Self.press(fresh, title: replacement.title) {
                return
            }
            if target.kind == .claude, target.isConversation, let chatID = target.identifier,
               let url = URL(string: "claude://claude.ai/chat/\(chatID)"),
               NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
                DispatchQueue.main.async {
                    NSWorkspace.shared.open(url)
                }
                return
            }
            FastLog.info("AgentAX: selection no longer available")
        }
    }

    private static func press(_ target: AgentTabTarget, title: String) -> Bool {
        if let identifier = target.identifier {
            let actual = target.isConversation ? conversationID(target.element, kind: target.kind)
                : attribute(target.element, "AXDOMIdentifier") as? String
            guard actual == identifier else { return false }
        } else {
            guard label(target.element, includeDescendants: target.kind == .claude) == title else { return false }
        }
        let app = AXUIElementCreateApplication(target.pid)
        if attribute(target.window, kAXMinimizedAttribute) as? Bool == true {
            AXUIElementSetAttributeValue(target.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        if focusedWindow(app).map({ CFEqual($0, target.window) }) != true {
            if target.windowID != 0 { _ = PrivateAPIs.focusWindow(pid: target.pid, windowID: target.windowID) }
            AXUIElementPerformAction(target.window, kAXRaiseAction as CFString)
        }
        return AXUIElementPerformAction(target.element, kAXPressAction as CFString) == .success
    }

    private static func stillSelected(_ target: AgentTabTarget, title: String) -> Bool {
        if !target.isConversation { return selectedTab(target.element) }
        if let page = attribute(target.element, "AXARIACurrent") as? String { return page == "page" }
        if target.kind == .antigravity, let parent = attribute(target.element, kAXParentAttribute) {
            let classes = attribute(parent as! AXUIElement, "AXDOMClassList") as? [String] ?? []
            if classes.contains("agy-sidebar-row") { return classes.contains("bg-background") }
        }
        let rawTitle = attribute(target.window, kAXTitleAttribute) as? String ?? ""
        let windowTitle = target.kind == .claude ? cleanClaudeTitle(rawTitle) : rawTitle
        return windowTitle == title
    }

    private struct Entry {
        let element: AXUIElement
        let title: String
        let identity: String?
        let selected: Bool
        let isConversation: Bool
    }

    private struct Node {
        static let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute, "AXDOMClassList", "AXDOMIdentifier"] as CFArray
        let role: String
        let subrole: String
        let children: [AXUIElement]
        let classes: [String]
        let domID: String

        init?(_ element: AXUIElement) {
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.keys, [], &raw) == .success,
                  let values = raw as? [AnyObject], values.count == 5, let role = values[0] as? String else { return nil }
            self.role = role
            subrole = values[1] as? String ?? ""
            children = values[2] as? [AXUIElement] ?? []
            classes = values[3] as? [String] ?? []
            domID = values[4] as? String ?? ""
        }
    }

    private struct Scan {
        let kind: AgentTabTarget.Kind
        let deadline: CFAbsoluteTime
        var visited = 0
        var sidebars: [(AXUIElement, String?)] = []
        var claudeWebAreas: [(AXUIElement, String?)] = []
        var tabs: [Entry] = []
        var conversations: [Entry] = []

        mutating func entries(in window: AXUIElement) -> [Entry] {
            findGroups(window, depth: 0, inWebArea: false, activeChat: nil)
            if tabs.count >= 2 { return tabs }
            for (root, current) in sidebars {
                readSidebar(root, depth: 0, activeChat: current)
            }
            if kind == .claude && conversations.isEmpty {
                for (webArea, current) in claudeWebAreas {
                    readClaudeFallback(webArea, depth: 0, activeChat: current)
                }
            }
            return conversations.isEmpty ? tabs : conversations
        }

        mutating func findGroups(_ element: AXUIElement, depth: Int, inWebArea: Bool, activeChat: String?) {
            let groupLimit = kind == .claude ? 900 : 320
            guard depth <= 28, visited < groupLimit, CFAbsoluteTimeGetCurrent() < deadline,
                  let node = Node(element) else { return }
            visited += 1
            var current = activeChat
            if node.role == "AXWebArea" {
                guard !inWebArea, !node.children.isEmpty else { return }
                if kind == .antigravity {
                    current = conversationID(element, kind: .antigravity)
                } else if kind == .claude {
                    current = conversationID(element, kind: .claude)
                    claudeWebAreas.append((element, current))
                }
            } else if !inWebArea && kind == .claude && node.role == kAXTabGroupRole {
                collectTabButtons(from: node)
                return
            } else if inWebArea && (node.subrole == "AXLandmarkNavigation"
                                    || (kind == .claude && node.subrole == "AXLandmarkComplementary")) {
                switch kind {
                case .codex:
                    if node.classes.contains("sidebar-foreground") { sidebars.append((element, current)) }
                case .antigravity:
                    if node.classes.contains("bg-sidebar") { sidebars.append((element, current)) }
                case .claude:
                    sidebars.append((element, current))
                }
                return
            } else if inWebArea && kind != .claude && node.role == kAXTabGroupRole {
                collectTabButtons(from: node)
                return
            } else if inWebArea {
                guard [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, kAXSplitGroupRole, kAXToolbarRole].contains(node.role),
                      node.subrole != "AXTabPanel",
                      node.subrole != "AXLandmarkRegion",
                      !(kind == .claude && node.subrole == "AXLandmarkMain"),
                      !node.classes.contains("md-table-bleed") else { return }
            }
            for child in node.children {
                findGroups(child, depth: depth + 1, inWebArea: inWebArea || node.role == "AXWebArea", activeChat: current)
            }
        }

        private mutating func collectTabButtons(from node: Node) {
            for child in node.children {
                guard let button = Node(child), button.subrole == "AXTabButton",
                      kind != .codex || button.domID.hasPrefix("app-shell-tab-"),
                      let title = label(child, includeDescendants: kind == .claude) else { continue }
                tabs.append(Entry(element: child, title: title, identity: button.domID.isEmpty ? nil : button.domID,
                                  selected: selectedTab(child), isConversation: false))
            }
        }

        mutating func readSidebar(_ element: AXUIElement, depth: Int, activeChat: String?) {
            let sidebarLimit = kind == .claude ? 2600 : 1200
            guard depth <= 22, visited < sidebarLimit, CFAbsoluteTimeGetCurrent() < deadline,
                  let node = Node(element) else { return }
            visited += 1
            switch kind {
            case .codex:
                if node.subrole == "AXApplicationGroup", node.classes.contains("sidebar-item") {
                    guard let primary = node.children.first(where: { child in
                        guard let button = Node(child) else { return false }
                        return button.role == kAXButtonRole && button.classes.contains("before:sidebar-item")
                    }), let title = label(primary) else { return }
                    conversations.append(Entry(element: primary, title: title, identity: nil,
                                               selected: attribute(primary, "AXARIACurrent") as? String == "page", isConversation: true))
                    return
                }
            case .antigravity:
                if node.role == "AXLink" {
                    guard let id = conversationID(element, kind: .antigravity), let title = label(element) else { return }
                    conversations.append(Entry(element: element, title: title, identity: id,
                                               selected: id == activeChat, isConversation: true))
                    return
                }
            case .claude:
                if node.role == "AXLink" {
                    guard let id = conversationID(element, kind: .claude),
                          let title = label(element, includeDescendants: true) else { return }
                    let isSelected = id == activeChat || attribute(element, "AXARIACurrent") as? String == "page"
                    conversations.append(Entry(element: element, title: title, identity: id,
                                               selected: isSelected, isConversation: true))
                    return
                }
            }
            guard [kAXGroupRole, kAXListRole, kAXScrollAreaRole, kAXOutlineRole, kAXRowRole,
                   kAXSplitGroupRole, "AXWebArea"].contains(node.role) else { return }
            for child in node.children { readSidebar(child, depth: depth + 1, activeChat: activeChat) }
        }

        mutating func readClaudeFallback(_ element: AXUIElement, depth: Int, activeChat: String?) {
            guard depth <= 24, visited < 3200, CFAbsoluteTimeGetCurrent() < deadline,
                  let node = Node(element) else { return }
            visited += 1
            if node.subrole == "AXLandmarkMain" { return }
            if node.role == "AXLink" {
                guard let id = conversationID(element, kind: .claude),
                      let title = label(element, includeDescendants: true) else { return }
                let isSelected = id == activeChat || attribute(element, "AXARIACurrent") as? String == "page"
                conversations.append(Entry(element: element, title: title, identity: id,
                                           selected: isSelected, isConversation: true))
                return
            }
            guard [kAXGroupRole, kAXListRole, kAXScrollAreaRole, kAXOutlineRole, kAXRowRole,
                   kAXSplitGroupRole, "AXWebArea"].contains(node.role) else { return }
            for child in node.children { readClaudeFallback(child, depth: depth + 1, activeChat: activeChat) }
        }
    }

    private static func conversationID(_ element: AXUIElement, kind: AgentTabTarget.Kind) -> String? {
        guard let value = attribute(element, kAXURLAttribute) else { return nil }
        let rawURL = (value as? URL)?.absoluteString ?? (value as? String)
        guard let rawURL else { return nil }
        switch kind {
        case .antigravity:
            guard let url = URL(string: rawURL),
                  url.pathComponents.count == 3, url.pathComponents[1] == "c",
                  let uuid = UUID(uuidString: url.lastPathComponent) else { return nil }
            return uuid.uuidString
        case .claude:
            guard let chatID = TodoAnchor.claudeChatID(fromURL: rawURL),
                  chatID.lowercased() != "new" else { return nil }
            return chatID
        case .codex:
            return nil
        }
    }

    private static func cleanClaudeTitle(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" - Claude", " – Claude", " | Claude"] where t.hasSuffix(suffix) {
            t = String(t.dropLast(suffix.count))
        }
        return t
    }

    private static func focusedWindow(_ app: AXUIElement) -> AXUIElement? {
        guard let window = attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute),
              !CFEqual(window, app) else { return nil }
        return (window as! AXUIElement)
    }

    private static func selectedTab(_ element: AXUIElement) -> Bool {
        attribute(element, kAXSelectedAttribute) as? Bool == true || attribute(element, kAXValueAttribute) as? Bool == true
    }

    private static func label(_ element: AXUIElement, includeDescendants: Bool = false) -> String? {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let text = (attribute(element, key) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                return text
            }
        }
        if includeDescendants {
            return descendantText(element, depth: 0)
        }
        return nil
    }

    private static func descendantText(_ element: AXUIElement, depth: Int) -> String? {
        guard depth < 4, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for child in children.prefix(8) {
            let role = attribute(child, kAXRoleAttribute) as? String ?? ""
            if role == kAXStaticTextRole,
               let text = (attribute(child, kAXValueAttribute) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                return text
            }
            if let nested = descendantText(child, depth: depth + 1) {
                return nested
            }
        }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
}
