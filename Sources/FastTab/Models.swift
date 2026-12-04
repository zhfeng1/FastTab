import AppKit
import ApplicationServices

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
    case jetBrainsAX(pid: pid_t, element: AXUIElement)
    case nativeWindowAX(pid: pid_t, windowKey: String, element: AXUIElement)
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
