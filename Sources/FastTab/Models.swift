import AppKit
import ApplicationServices
import Carbon

enum SwitcherMode: Equatable {
    case windows
    case tabs(appName: String, bundleIdentifier: String)
    case sameAppWindows(appName: String, bundleIdentifier: String)

    var badgeText: String {
        switch self {
        case .windows:
            return "窗口切换"
        case .tabs(let appName, _):
            return "页签 · \(appName)"
        case .sameAppWindows(let appName, _):
            return "同应用窗口 · \(appName)"
        }
    }

    var modifierKind: ModifierKind {
        switch self {
        case .windows:
            return .command
        case .tabs, .sameAppWindows:
            return .option
        }
    }
}

enum ModifierKind: Equatable {
    case command
    case option
    case control
    case shift

    var doubleTapTrigger: SwitchTrigger {
        switch self {
        case .command: return .doubleCommand
        case .option: return .doubleOption
        case .control: return .doubleControl
        case .shift: return .doubleShift
        }
    }
}

enum SwitchTrigger: String, CaseIterable {
    case commandTab = "commandTab"
    case optionTab = "optionTab"
    case doubleCommand = "doubleCommand"
    case doubleOption = "doubleOption"
    case doubleControl = "doubleControl"
    case doubleShift = "doubleShift"
    case disabled = "disabled"

    static let allChoices: [SwitchTrigger] = [
        .commandTab, .optionTab, .doubleCommand, .doubleOption, .doubleControl, .doubleShift, .disabled
    ]

    static let doubleTapChoices: [SwitchTrigger] = [
        .doubleCommand, .doubleOption, .doubleControl, .doubleShift, .disabled
    ]

    var displayName: String {
        switch self {
        case .commandTab: return "⌘ + Tab"
        case .optionTab: return "⌥ + Tab"
        case .doubleCommand: return "双击 ⌘"
        case .doubleOption: return "双击 ⌥"
        case .doubleControl: return "双击 ⌃"
        case .doubleShift: return "双击 ⇧"
        case .disabled: return "关闭"
        }
    }

    var modifierKind: ModifierKind? {
        switch self {
        case .commandTab: return .command
        case .optionTab: return .option
        case .doubleCommand, .doubleOption, .doubleControl, .doubleShift, .disabled: return nil
        }
    }

    var isDoubleTap: Bool {
        switch self {
        case .doubleCommand, .doubleOption, .doubleControl, .doubleShift:
            return true
        case .commandTab, .optionTab, .disabled:
            return false
        }
    }
}

enum SwitchActionKind: Equatable {
    case windows
    case tabs
    case launcher
    case todo
}

struct QuickLaunchBinding: Codable, Equatable {
    var key: String              // Single uppercase key: "A"..."Z" or "0"..."9"
    var appName: String
    var bundleIdentifier: String
    var appPath: String
}

enum QuickLaunchKey {
    static let allKeys: [String] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").map { String($0) }

    private static let keyCodeToChar: [Int64: String] = [
        Int64(kVK_ANSI_A): "A",
        Int64(kVK_ANSI_B): "B",
        Int64(kVK_ANSI_C): "C",
        Int64(kVK_ANSI_D): "D",
        Int64(kVK_ANSI_E): "E",
        Int64(kVK_ANSI_F): "F",
        Int64(kVK_ANSI_G): "G",
        Int64(kVK_ANSI_H): "H",
        Int64(kVK_ANSI_I): "I",
        Int64(kVK_ANSI_J): "J",
        Int64(kVK_ANSI_K): "K",
        Int64(kVK_ANSI_L): "L",
        Int64(kVK_ANSI_M): "M",
        Int64(kVK_ANSI_N): "N",
        Int64(kVK_ANSI_O): "O",
        Int64(kVK_ANSI_P): "P",
        Int64(kVK_ANSI_Q): "Q",
        Int64(kVK_ANSI_R): "R",
        Int64(kVK_ANSI_S): "S",
        Int64(kVK_ANSI_T): "T",
        Int64(kVK_ANSI_U): "U",
        Int64(kVK_ANSI_V): "V",
        Int64(kVK_ANSI_W): "W",
        Int64(kVK_ANSI_X): "X",
        Int64(kVK_ANSI_Y): "Y",
        Int64(kVK_ANSI_Z): "Z",
        Int64(kVK_ANSI_0): "0",
        Int64(kVK_ANSI_1): "1",
        Int64(kVK_ANSI_2): "2",
        Int64(kVK_ANSI_3): "3",
        Int64(kVK_ANSI_4): "4",
        Int64(kVK_ANSI_5): "5",
        Int64(kVK_ANSI_6): "6",
        Int64(kVK_ANSI_7): "7",
        Int64(kVK_ANSI_8): "8",
        Int64(kVK_ANSI_9): "9",
        Int64(kVK_ANSI_Keypad0): "0",
        Int64(kVK_ANSI_Keypad1): "1",
        Int64(kVK_ANSI_Keypad2): "2",
        Int64(kVK_ANSI_Keypad3): "3",
        Int64(kVK_ANSI_Keypad4): "4",
        Int64(kVK_ANSI_Keypad5): "5",
        Int64(kVK_ANSI_Keypad6): "6",
        Int64(kVK_ANSI_Keypad7): "7",
        Int64(kVK_ANSI_Keypad8): "8",
        Int64(kVK_ANSI_Keypad9): "9"
    ]

    static func keyString(forKeyCode keyCode: Int64) -> String? {
        keyCodeToChar[keyCode]
    }

    static func sortOrder(_ key: String) -> Int {
        allKeys.firstIndex(of: key.uppercased()) ?? Int.max
    }
}

struct WindowInfo {
    let windowID: CGWindowID
    let pid: pid_t
    let appName: String
    let bundleIdentifier: String
    var title: String
    var isMinimized: Bool
    var axElement: AXUIElement?
    var icon: NSImage?
    var lastFocusedAt: TimeInterval

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }
}

enum TabItemBackend {
    case chromiumAppleScript(appName: String, bundleIdentifier: String, windowIndex: Int, tabIndex: Int, url: String)
    case agentAX(AgentTabTarget)
    case jetBrainsAX(pid: pid_t, windowID: CGWindowID, windowElement: AXUIElement?, element: AXUIElement?)
    case nativeWindowAX(pid: pid_t, windowKey: String, windowID: CGWindowID, windowElement: AXUIElement?, element: AXUIElement?)
    case fallbackWindow(WindowInfo)
}

struct SwitcherItem {
    let id: String
    let title: String
    let subtitle: String
    let icon: NSImage?
    let isCurrent: Bool
    let isMinimized: Bool
    let badge: String?
    let payload: Payload

    enum Payload {
        case window(WindowInfo)
        case tab(TabItemBackend)
    }
}

// MARK: - Todo

/// Where a todo was captured, so it can jump back to the exact browser tab / IDE tab / Claude conversation / window.
struct TodoAnchor: Codable, Equatable {
    enum Identity: Hashable {
        case page(String)
        case codex(UUID)
        case unboundCodex(String)
        case claude(String)
        case editor(String, CGWindowID, String)
    }

    enum Kind: String, Codable {
        case browserTab
        case editorTab          // JetBrains / native NSWindow tab bars
        case claudeConversation // Claude desktop app (Electron)
        case window
    }

    var kind: Kind
    var bundleIdentifier: String
    var appName: String
    var windowID: CGWindowID
    var windowTitle: String
    var tabTitle: String?
    var url: String?
    var codexThreadID: UUID?

    var codexTitle: String? {
        guard bundleIdentifier == CodexThreadIndex.bundleIdentifier else { return nil }
        let title = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != appName, title != "Codex", title != "ChatGPT" else { return nil }
        return title
    }

    var identity: Identity? {
        if bundleIdentifier == CodexThreadIndex.bundleIdentifier {
            if let codexThreadID { return .codex(codexThreadID) }
            return codexTitle.map(Identity.unboundCodex)
        }
        switch kind {
        case .browserTab:
            guard let url, !url.isEmpty else { return nil }
            guard var parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return .page(url) }
            parts.scheme = scheme
            parts.host = parts.host?.lowercased()
            if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
            if parts.path.isEmpty { parts.path = "/" }
            return .page(parts.string ?? url)
        case .claudeConversation:
            return claudeChatID.map(Identity.claude)
        case .editorTab:
            guard windowID != 0, let tabTitle, !tabTitle.isEmpty else { return nil }
            return .editor(bundleIdentifier, windowID, tabTitle)
        case .window:
            return nil
        }
    }

    /// Short human-readable description shown in the HUD.
    var displayText: String {
        if let codexTitle {
            return codexThreadID == nil ? "Codex · 未绑定会话 · \(codexTitle)" : "Codex · \(codexTitle)"
        }
        let detail = (tabTitle?.isEmpty == false ? tabTitle : nil)
            ?? (windowTitle.isEmpty ? nil : windowTitle)
        if let detail, detail != appName {
            return "\(appName) · \(detail)"
        }
        return appName
    }

    /// Default title prefilled in the todo input field when capturing this context.
    var suggestedTitle: String {
        if let codexTitle {
            return codexTitle
        }
        if let tab = tabTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !tab.isEmpty {
            return tab
        }
        let win = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !win.isEmpty {
            return win
        }
        return appName
    }

    /// Claude conversation id parsed from a claude.ai URL ("/chat/<uuid>").
    var claudeChatID: String? {
        guard let url else { return nil }
        return TodoAnchor.claudeChatID(fromURL: url)
    }

    static func claudeChatID(fromURL url: String) -> String? {
        guard let range = url.range(of: "/chat/") else { return nil }
        let rest = url[range.upperBound...]
        let id = rest.prefix { $0.isLetter || $0.isNumber || $0 == "-" }
        return id.isEmpty ? nil : String(id)
    }

    /// Whether two anchors point at the same place (used to detect "I'm already in this todo's context").
    func isSameContext(as other: TodoAnchor) -> Bool {
        guard bundleIdentifier == other.bundleIdentifier else { return false }
        if let identity { return identity == other.identity }
        if bundleIdentifier == CodexThreadIndex.bundleIdentifier { return false }
        if let a = url, let b = other.url, !a.isEmpty, !b.isEmpty { return a == b }
        if let a = tabTitle, let b = other.tabTitle, !a.isEmpty { return a == b && windowID == other.windowID }
        return windowID != 0 && windowID == other.windowID
    }
}

struct TodoItem: Codable, Equatable, Identifiable {
    let id: UUID
    var text: String
    private(set) var isDone: Bool
    private(set) var completedAt: Date?
    let createdAt: Date
    var lastVisitedAt: Date
    var anchor: TodoAnchor?

    var archiveAt: Date? {
        guard isDone else { return nil }
        return completedAt?.addingTimeInterval(10 * 60) ?? .distantPast
    }

    mutating func setDone(_ done: Bool) {
        isDone = done
        completedAt = done ? Date() : nil
    }

    init(text: String, anchor: TodoAnchor?) {
        self.id = UUID()
        self.text = text
        self.isDone = false
        self.createdAt = Date()
        self.lastVisitedAt = Date()
        self.anchor = anchor
    }
}
