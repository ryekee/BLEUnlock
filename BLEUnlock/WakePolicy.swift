import Foundation
import IOKit

enum LidState {
    case open, closed, unknown
    static func read() -> LidState {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return .unknown }
        defer { IOObjectRelease(root) }
        if let flag = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString,
                                                      kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool {
            return flag ? .closed : .open
        }
        // Desktop Macs do not have a clamshell. Missing data on a laptop must not authorize wake.
        var model = [CChar](repeating: 0, count: 128)
        var size = model.count
        guard sysctlbyname("hw.model", &model, &size, nil, 0) == 0 else { return .unknown }
        let name = String(cString: model)
        if name.hasPrefix("MacBook") { return .unknown }
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if battery != 0 { IOObjectRelease(battery); return .unknown }
        return .open
    }
}

struct WakePolicy {
    private(set) var armed = false
    mutating func depart() { armed = true }
    mutating func reset() { armed = false }

    mutating func arrive(enabled: Bool, displayAsleep: Bool, systemAsleep: Bool,
                         manuallyLocked: Bool, lid: LidState) -> Bool {
        defer { reset() }
        return armed && enabled && displayAsleep && !systemAsleep && !manuallyLocked && lid == .open
    }
}
