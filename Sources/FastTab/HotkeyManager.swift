import AppKit
import ApplicationServices
import Carbon

protocol HotkeyManagerDelegate: AnyObject {
    var isSwitcherActive: Bool { get }
    var activeModifier: ModifierKind? { get }
    func hotkeyDidTriggerCommandTab(reverse: Bool)
    func hotkeyDidTriggerOptionTab(reverse: Bool)
    func hotkeyDidReleaseModifier(_ modifier: ModifierKind)
    func hotkeyDidPressEscape()
    func hotkeyDidPressCloseItem()
    func hotkeyDidPressArrow(next: Bool)
    func hotkeyDidPressCommit()
    func hotkeyDidPressOpenSettings()
    func hotkeyDidObserveExternalClose()
}

/// Ultra-low-latency CGEventTap for intercepting Cmd+Tab and Opt+Tab without blocking input.
final class HotkeyManager {
    weak var delegate: HotkeyManagerDelegate?

    var enableCommandTab: Bool = true
    var enableOptionTab: Bool = true

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private let kTabKeyCode: Int64 = 48
    private let kEscapeKeyCode: Int64 = 53
    private let kWKeyCode: Int64 = 13
    private let kQKeyCode: Int64 = 12
    private let kReturnKeyCode: Int64 = 36
    private let kSpaceKeyCode: Int64 = 49
    private let kUpArrowKeyCode: Int64 = 126
    private let kDownArrowKeyCode: Int64 = 125
    private let kLeftArrowKeyCode: Int64 = 123
    private let kRightArrowKeyCode: Int64 = 124
    private let kGraveKeyCode: Int64 = 50
    private let kCommaKeyCode: Int64 = 43

    var isRunning: Bool {
        eventTap != nil
    }

    @discardableResult
    func start() -> Bool {
        if eventTap != nil { return true }
        guard AXIsProcessTrusted() else { return false }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
            return manager.handleEvent(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            FastLog.info("CGEventTap disabled (\(type.rawValue)), re-enabling")
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let delegate else {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        let hasCmd = flags.contains(.maskCommand)
        let hasOpt = flags.contains(.maskAlternate)
        let hasCtrl = flags.contains(.maskControl)
        let hasShift = flags.contains(.maskShift)

        if type == .flagsChanged {
            if let activeMod = delegate.activeModifier {
                if activeMod == .command && !hasCmd {
                    delegate.hotkeyDidReleaseModifier(.command)
                } else if activeMod == .option && !hasOpt {
                    delegate.hotkeyDidReleaseModifier(.option)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        // 1. Trigger / cycle Command + Tab (window switcher)
        if enableCommandTab && keyCode == kTabKeyCode && hasCmd && !hasOpt && !hasCtrl {
            delegate.hotkeyDidTriggerCommandTab(reverse: hasShift)
            return nil
        }

        // 2. Trigger / cycle Option + Tab (same-window tab switcher)
        if enableOptionTab && keyCode == kTabKeyCode && hasOpt && !hasCmd && !hasCtrl {
            delegate.hotkeyDidTriggerOptionTab(reverse: hasShift)
            return nil
        }

        // 3. Controls while switcher is active
        guard delegate.isSwitcherActive else {
            // Passively observe Cmd+W / Cmd+Q (never consume) to immediately purge stale window/tab caches
            if hasCmd && !hasOpt && !hasCtrl && (keyCode == kWKeyCode || keyCode == kQKeyCode) {
                DispatchQueue.main.async { [weak delegate] in
                    delegate?.hotkeyDidObserveExternalClose()
                }
            }
            return Unmanaged.passUnretained(event)
        }

        switch keyCode {
        case kEscapeKeyCode:
            delegate.hotkeyDidPressEscape()
            return nil
        case kDownArrowKeyCode, kRightArrowKeyCode:
            delegate.hotkeyDidPressArrow(next: true)
            return nil
        case kUpArrowKeyCode, kLeftArrowKeyCode:
            delegate.hotkeyDidPressArrow(next: false)
            return nil
        case kGraveKeyCode:
            // Cmd+` while Cmd+Tab is open moves backward smoothly
            if delegate.activeModifier == .command && hasCmd {
                delegate.hotkeyDidPressArrow(next: false)
                return nil
            }
        case kWKeyCode:
            delegate.hotkeyDidPressCloseItem()
            return nil
        case kReturnKeyCode, kSpaceKeyCode:
            delegate.hotkeyDidPressCommit()
            return nil
        case kCommaKeyCode:
            if hasCmd && !hasCtrl {
                delegate.hotkeyDidPressOpenSettings()
                return nil
            }
        default:
            break
        }

        return Unmanaged.passUnretained(event)
    }
}
