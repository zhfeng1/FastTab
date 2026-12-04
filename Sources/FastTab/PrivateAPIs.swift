import AppKit
import ApplicationServices
import Darwin

/// Safe dynamic wrappers for private macOS window APIs used by fast window switchers (e.g. AltTab).
enum PrivateAPIs {
    private typealias AXUIElementGetWindowFunc = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias GetProcessForPIDFunc = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SLPSSetFrontProcessWithOptionsFunc = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias SLPSPostEventRecordToFunc = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias SLSMainConnectionIDFunc = @convention(c) () -> UInt32
    private typealias SLSGetActiveSpaceFunc = @convention(c) (UInt32) -> UInt64
    private typealias SLSCopySpacesForWindowsFunc = @convention(c) (UInt32, UInt32, CFArray) -> CFArray?

    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    private static let skyLightHandle: UnsafeMutableRawPointer? = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static let axUIElementGetWindowFn: AXUIElementGetWindowFunc? = {
        guard let sym = dlsym(rtldDefault, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(sym, to: AXUIElementGetWindowFunc.self)
    }()

    private static let getProcessForPIDFn: GetProcessForPIDFunc? = {
        guard let sym = dlsym(rtldDefault, "GetProcessForPID") else { return nil }
        return unsafeBitCast(sym, to: GetProcessForPIDFunc.self)
    }()

    private static let slpsSetFrontProcessFn: SLPSSetFrontProcessWithOptionsFunc? = {
        guard let sym = dlsym(skyLightHandle ?? rtldDefault, "_SLPSSetFrontProcessWithOptions") else { return nil }
        return unsafeBitCast(sym, to: SLPSSetFrontProcessWithOptionsFunc.self)
    }()

    private static let slpsPostEventRecordToFn: SLPSPostEventRecordToFunc? = {
        guard let sym = dlsym(skyLightHandle ?? rtldDefault, "SLPSPostEventRecordTo") else { return nil }
        return unsafeBitCast(sym, to: SLPSPostEventRecordToFunc.self)
    }()

    private static let slsMainConnectionIDFn: SLSMainConnectionIDFunc? = {
        guard let sym = dlsym(skyLightHandle ?? rtldDefault, "SLSMainConnectionID") else { return nil }
        return unsafeBitCast(sym, to: SLSMainConnectionIDFunc.self)
    }()

    private static let slsGetActiveSpaceFn: SLSGetActiveSpaceFunc? = {
        let sym = dlsym(skyLightHandle ?? rtldDefault, "CGSGetActiveSpace")
            ?? dlsym(skyLightHandle ?? rtldDefault, "SLSGetActiveSpace")
        guard let sym else { return nil }
        return unsafeBitCast(sym, to: SLSGetActiveSpaceFunc.self)
    }()

    private static let slsCopySpacesForWindowsFn: SLSCopySpacesForWindowsFunc? = {
        let sym = dlsym(skyLightHandle ?? rtldDefault, "SLSCopySpacesForWindows")
            ?? dlsym(skyLightHandle ?? rtldDefault, "CGSCopySpacesForWindows")
        guard let sym else { return nil }
        return unsafeBitCast(sym, to: SLSCopySpacesForWindowsFunc.self)
    }()

    static func activeSpaceID() -> UInt64? {
        guard let getCID = slsMainConnectionIDFn,
              let getActive = slsGetActiveSpaceFn else { return nil }
        let cid = getCID()
        let space = getActive(cid)
        return space != 0 ? space : nil
    }

    static func spaceIDs(for windowID: CGWindowID) -> [UInt64] {
        guard let getCID = slsMainConnectionIDFn,
              let copySpaces = slsCopySpacesForWindowsFn else { return [] }
        let cid = getCID()
        // 0x7 = all user + fullscreen spaces
        guard let arr = copySpaces(cid, 0x7, [NSNumber(value: windowID)] as CFArray) as? [NSNumber] else {
            return []
        }
        return arr.map(\.uint64Value)
    }

    static func windowExistsInAnySpace(_ windowID: CGWindowID) -> Bool {
        !spaceIDs(for: windowID).isEmpty
    }

    static func windowID(for element: AXUIElement) -> CGWindowID? {
        guard let fn = axUIElementGetWindowFn else { return nil }
        var wid: CGWindowID = 0
        let err = fn(element, &wid)
        return (err == .success && wid != 0) ? wid : nil
    }

    /// Brings a specific window to the front cleanly without raising unrelated windows of the same app.
    @discardableResult
    static func focusWindow(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let getPSN = getProcessForPIDFn,
              let setFront = slpsSetFrontProcessFn else {
            return false
        }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }

        // kCPSUserGenerated (0x200) | kCPSNoKey (0x0) -> 0x200 brings only the target window to front
        let status = setFront(&psn, windowID, 0x200)

        // Post makeKeyWindow event record so keyboard focus reliably lands on the target window
        if let postEvent = slpsPostEventRecordToFn, windowID != 0 {
            var bytes = [UInt8](repeating: 0, count: 0xf8)
            bytes[0x04] = 0xf8
            bytes[0x3a] = 0x10
            var wid = windowID
            memcpy(&bytes[0x3c], &wid, MemoryLayout<CGWindowID>.size)
            memset(&bytes[0x20], 0xff, 0x10)
            bytes[0x08] = 0x01
            _ = postEvent(&psn, &bytes)
            bytes[0x08] = 0x02
            _ = postEvent(&psn, &bytes)
        }
        return status == .success
    }
}
