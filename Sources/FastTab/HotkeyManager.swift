import AppKit
import ApplicationServices
import Carbon

protocol HotkeyManagerDelegate: AnyObject {
    var isSwitcherActive: Bool { get }
    var activeModifier: ModifierKind? { get }
    func hotkeyDidTrigger(action: SwitchActionKind, trigger: SwitchTrigger, reverse: Bool)
    func hotkeyDidReleaseModifier(_ modifier: ModifierKind)
    func hotkeyDidPressEscape()
    func hotkeyDidPressCloseItem()
    func hotkeyDidPressArrow(next: Bool)
    func hotkeyDidPressCommit()
    func hotkeyDidPressOpenSettings()
    func hotkeyDidObserveExternalClose()
}

/// Ultra-low-latency CGEventTap for intercepting Cmd+Tab, Opt+Tab, and double-tap Cmd/Opt without blocking input.
final class HotkeyManager {
    weak var delegate: HotkeyManagerDelegate?

    var windowTrigger: SwitchTrigger = .commandTab
    var tabTrigger: SwitchTrigger = .optionTab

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

    // Double-tap modifier state machine (pure modifier taps only; invalidated by any keyDown or other modifier)
    private var tapHeldModifier: ModifierKind?
    private var tapDownTime: CFAbsoluteTime = 0
    private var tapIsClean: Bool = false
    private var tapIsSecondPress: Bool = false
    private var lastCleanTapModifier: ModifierKind?
    private var lastCleanTapUpTime: CFAbsoluteTime = 0

    private let maxSingleTapHold: CFTimeInterval = 0.25
    private let maxSecondTapHold: CFTimeInterval = 0.28
    private let maxDoubleTapGap: CFTimeInterval = 0.32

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
                    resetDoubleTapState()
                    delegate.hotkeyDidReleaseModifier(.command)
                    return Unmanaged.passUnretained(event)
                } else if activeMod == .option && !hasOpt {
                    resetDoubleTapState()
                    delegate.hotkeyDidReleaseModifier(.option)
                    return Unmanaged.passUnretained(event)
                }
            }
            handleDoubleTapFlagsChanged(hasCmd: hasCmd, hasOpt: hasOpt, hasCtrl: hasCtrl, hasShift: hasShift, delegate: delegate)
            return Unmanaged.passUnretained(event)
        }

        // Any non-modifier keyDown cancels in-progress pure modifier double-tap detection
        if type == .keyDown {
            resetDoubleTapState()
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        // 1. Trigger / cycle Command + Tab
        if keyCode == kTabKeyCode && hasCmd && !hasOpt && !hasCtrl,
           let action = action(for: .commandTab) {
            delegate.hotkeyDidTrigger(action: action, trigger: .commandTab, reverse: hasShift)
            return nil
        }

        // 2. Trigger / cycle Option + Tab
        if keyCode == kTabKeyCode && hasOpt && !hasCmd && !hasCtrl,
           let action = action(for: .optionTab) {
            delegate.hotkeyDidTrigger(action: action, trigger: .optionTab, reverse: hasShift)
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
        case kTabKeyCode:
            // Bare Tab / Shift+Tab navigates smoothly in sticky double-tap HUD sessions
            if !hasCmd && !hasOpt && !hasCtrl {
                delegate.hotkeyDidPressArrow(next: !hasShift)
                return nil
            }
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
            // Cmd+` while a Command-held switcher is open moves backward smoothly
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

    private func action(for trigger: SwitchTrigger) -> SwitchActionKind? {
        guard trigger != .disabled else { return nil }
        if windowTrigger == trigger { return .windows }
        if tabTrigger == trigger { return .tabs }
        return nil
    }

    private func resetDoubleTapState() {
        tapHeldModifier = nil
        tapIsClean = false
        tapIsSecondPress = false
        lastCleanTapModifier = nil
        lastCleanTapUpTime = 0
    }

    private func handleDoubleTapFlagsChanged(
        hasCmd: Bool,
        hasOpt: Bool,
        hasCtrl: Bool,
        hasShift: Bool,
        delegate: HotkeyManagerDelegate
    ) {
        let doubleCmdEnabled = action(for: .doubleCommand) != nil
        let doubleOptEnabled = action(for: .doubleOption) != nil
        guard doubleCmdEnabled || doubleOptEnabled else {
            resetDoubleTapState()
            return
        }

        let now = CFAbsoluteTimeGetCurrent()

        // Any extra modifier invalidates a pure Cmd/Opt double-tap
        if hasCtrl || hasShift || (hasCmd && hasOpt) {
            resetDoubleTapState()
            return
        }

        let currentOnly: ModifierKind? = hasCmd ? .command : (hasOpt ? .option : nil)

        if let mod = currentOnly {
            let trigger: SwitchTrigger = (mod == .command) ? .doubleCommand : .doubleOption
            guard action(for: trigger) != nil else {
                resetDoubleTapState()
                return
            }

            // Transition: none -> single modifier pressed
            if tapHeldModifier == nil {
                tapHeldModifier = mod
                tapDownTime = now
                tapIsClean = true
                if lastCleanTapModifier == mod && (now - lastCleanTapUpTime) <= maxDoubleTapGap {
                    tapIsSecondPress = true
                } else {
                    tapIsSecondPress = false
                    lastCleanTapModifier = nil
                    lastCleanTapUpTime = 0
                }
            } else if tapHeldModifier != mod {
                resetDoubleTapState()
            }
        } else {
            // Transition: modifier released -> all modifiers up
            guard let held = tapHeldModifier else { return }
            let holdDuration = now - tapDownTime
            let clean = tapIsClean
            let wasSecond = tapIsSecondPress

            tapHeldModifier = nil
            tapIsClean = false
            tapIsSecondPress = false

            guard clean else {
                lastCleanTapModifier = nil
                lastCleanTapUpTime = 0
                return
            }

            if wasSecond {
                lastCleanTapModifier = nil
                lastCleanTapUpTime = 0
                if holdDuration <= maxSecondTapHold {
                    let trigger: SwitchTrigger = (held == .command) ? .doubleCommand : .doubleOption
                    if let action = action(for: trigger) {
                        delegate.hotkeyDidTrigger(action: action, trigger: trigger, reverse: false)
                    }
                }
            } else if holdDuration <= maxSingleTapHold {
                lastCleanTapModifier = held
                lastCleanTapUpTime = now
            } else {
                lastCleanTapModifier = nil
                lastCleanTapUpTime = 0
            }
        }
    }
}
