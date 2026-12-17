import AppKit
import ApplicationServices

struct AgentTabTarget {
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
        bundleIdentifier == CodexThreadIndex.bundleIdentifier || bundleIdentifier == Self.antigravity
    }

    func invalidateCache() {
        lock.withLock { snapshots.removeAll() }
    }

    func fetchTabs(app: NSRunningApplication, preferCache: Bool, mergeAllWindows: Bool) -> TabSnapshot? {
        guard AXIsProcessTrusted(), let bundleID = app.bundleIdentifier, supports(bundleIdentifier: bundleID) else { return nil }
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
        let isCodex = bundleID == CodexThreadIndex.bundleIdentifier
        let appName = isCodex ? "Codex" : "Antigravity"
        let icon = app.icon
        var items: [SwitcherItem] = []
        var seen = Set<String>()
        let deadline = CFAbsoluteTimeGetCurrent() + (preferCache ? 0.18 : 0.5)
        for (index, window) in windows.enumerated() {
            guard CFAbsoluteTimeGetCurrent() < deadline else { break }
            if let role = Self.attribute(window, kAXSubroleAttribute) as? String,
               !role.isEmpty, role != kAXStandardWindowSubrole { continue }
            var scan = Scan(isCodex: isCodex, deadline: deadline)
            let entries = scan.entries(in: window)
            guard !entries.isEmpty else { continue }
            let windowID = index == 0 ? focusedID : (PrivateAPIs.windowID(for: window) ?? 0)
            let minimized = Self.attribute(window, kAXMinimizedAttribute) as? Bool ?? false
            let windowTitle = Self.attribute(window, kAXTitleAttribute) as? String ?? ""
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
                let target = AgentTabTarget(pid: pid, windowID: windowID, windowKey: key, window: window,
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
            guard let snapshot = self.fetchTabs(app: app, preferCache: false, mergeAllWindows: mergeAllWindows),
                  let replacement = snapshot.items.first(where: { $0.id == item.id }),
                  case .tab(.agentAX(let fresh)) = replacement.payload,
                  Self.press(fresh, title: replacement.title) else {
                FastLog.info("AgentAX: selection no longer available")
                return
            }
        }
    }

    private static func press(_ target: AgentTabTarget, title: String) -> Bool {
        if let identifier = target.identifier {
            let actual = target.isConversation ? conversationID(target.element)?.uuidString
                : attribute(target.element, "AXDOMIdentifier") as? String
            guard actual == identifier else { return false }
        } else {
            guard label(target.element) == title else { return false }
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
        if let parent = attribute(target.element, kAXParentAttribute) {
            let classes = attribute(parent as! AXUIElement, "AXDOMClassList") as? [String] ?? []
            if classes.contains("agy-sidebar-row") { return classes.contains("bg-background") }
        }
        return attribute(target.window, kAXTitleAttribute) as? String == title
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
        let isCodex: Bool
        let deadline: CFAbsoluteTime
        var visited = 0
        var sidebars: [(AXUIElement, UUID?)] = []
        var tabs: [Entry] = []
        var conversations: [Entry] = []

        mutating func entries(in window: AXUIElement) -> [Entry] {
            findGroups(window, depth: 0, inWebArea: false, activeChat: nil)
            if tabs.count >= 2 { return tabs }
            for (root, current) in sidebars {
                readSidebar(root, depth: 0, activeChat: current)
            }
            return conversations.isEmpty ? tabs : conversations
        }

        mutating func findGroups(_ element: AXUIElement, depth: Int, inWebArea: Bool, activeChat: UUID?) {
            guard depth <= 28, visited < 320, CFAbsoluteTimeGetCurrent() < deadline,
                  let node = Node(element) else { return }
            visited += 1
            var current = activeChat
            if node.role == "AXWebArea" {
                guard !inWebArea, !node.children.isEmpty else { return }
                if !isCodex { current = conversationID(element) }
            } else if inWebArea && node.subrole == "AXLandmarkNavigation" {
                if node.classes.contains(isCodex ? "sidebar-foreground" : "bg-sidebar") {
                    sidebars.append((element, current))
                }
                return
            } else if inWebArea && node.role == kAXTabGroupRole {
                for child in node.children {
                    guard let button = Node(child), button.subrole == "AXTabButton",
                          !isCodex || button.domID.hasPrefix("app-shell-tab-"), let title = label(child) else { continue }
                    tabs.append(Entry(element: child, title: title, identity: button.domID.isEmpty ? nil : button.domID,
                                      selected: selectedTab(child), isConversation: false))
                }
                return
            } else if inWebArea {
                guard [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, kAXSplitGroupRole, kAXToolbarRole].contains(node.role),
                      node.subrole != "AXTabPanel", node.subrole != "AXLandmarkRegion",
                      !node.classes.contains("md-table-bleed") else { return }
            }
            for child in node.children {
                findGroups(child, depth: depth + 1, inWebArea: inWebArea || node.role == "AXWebArea", activeChat: current)
            }
        }

        mutating func readSidebar(_ element: AXUIElement, depth: Int, activeChat: UUID?) {
            guard depth <= 22, visited < 1200, CFAbsoluteTimeGetCurrent() < deadline,
                  let node = Node(element) else { return }
            visited += 1
            if isCodex, node.subrole == "AXApplicationGroup", node.classes.contains("sidebar-item") {
                guard let primary = node.children.first(where: { child in
                    guard let button = Node(child) else { return false }
                    return button.role == kAXButtonRole && button.classes.contains("before:sidebar-item")
                }), let title = label(primary) else { return }
                conversations.append(Entry(element: primary, title: title, identity: nil,
                                           selected: attribute(primary, "AXARIACurrent") as? String == "page", isConversation: true))
                return
            }
            if !isCodex, node.role == "AXLink" {
                guard let id = conversationID(element), let title = label(element) else { return }
                conversations.append(Entry(element: element, title: title, identity: id.uuidString,
                                           selected: id == activeChat, isConversation: true))
                return
            }
            guard [kAXGroupRole, kAXListRole, kAXScrollAreaRole, kAXOutlineRole, kAXRowRole].contains(node.role) else { return }
            for child in node.children { readSidebar(child, depth: depth + 1, activeChat: activeChat) }
        }

    }

    private static func conversationID(_ element: AXUIElement) -> UUID? {
        guard let value = attribute(element, kAXURLAttribute),
              let url = value as? URL ?? (value as? String).flatMap(URL.init(string:)),
              url.pathComponents.count == 3, url.pathComponents[1] == "c" else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }

    private static func focusedWindow(_ app: AXUIElement) -> AXUIElement? {
        guard let window = attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute),
              !CFEqual(window, app) else { return nil }
        return (window as! AXUIElement)
    }

    private static func selectedTab(_ element: AXUIElement) -> Bool {
        attribute(element, kAXSelectedAttribute) as? Bool == true || attribute(element, kAXValueAttribute) as? Bool == true
    }

    private static func label(_ element: AXUIElement) -> String? {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let text = attribute(element, key) as? String, !text.isEmpty { return text }
        }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
}
