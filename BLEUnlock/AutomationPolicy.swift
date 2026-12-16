import Foundation
import CoreGraphics

/// No event tap or keystroke data. Only compare HID event counts after proximity is confirmed.
struct InputCounts: Equatable {
    let keys: UInt32
    let left: UInt32
    let right: UInt32
    let other: UInt32

    static func read() -> Self {
        func count(_ type: CGEventType) -> UInt32 {
            CGEventSource.counterForEventType(.hidSystemState, eventType: type)
        }
        return Self(keys: count(.keyDown), left: count(.leftMouseDown),
                    right: count(.rightMouseDown), other: count(.otherMouseDown))
    }

    static func inputAge() -> TimeInterval {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].map {
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0)
        }.min() ?? .infinity
    }

    func advanced(from previous: Self) -> Bool {
        keys > previous.keys || left > previous.left || right > previous.right || other > previous.other
    }
}

struct InteractionGate {
    private var baseline: InputCounts?
    private var wakeInputAt: TimeInterval?
    private var authorizedUntil: TimeInterval?
    private var consumed = false
    var isWaiting: Bool { baseline != nil }

    mutating func reset() { self = InteractionGate() }

    mutating func observe(_ counts: InputCounts, at now: TimeInterval, displayAwake: Bool,
                          inputAge: @autoclosure () -> TimeInterval = 0) -> Bool {
        guard !consumed else { return false }
        guard let previous = baseline else {
            baseline = counts
            return false
        }
        if counts.advanced(from: previous) {
            baseline = counts
            let age = inputAge()
            wakeInputAt = (0...2).contains(age) ? now - age : nil
        }
        guard displayAwake, let input = wakeInputAt, (0...2).contains(now - input) else { return false }
        wakeInputAt = nil
        baseline = nil
        consumed = true
        authorizedUntil = now + 6 // Existing login UI readiness deadline is five seconds.
        return true
    }

    func allows(at now: TimeInterval) -> Bool {
        guard let deadline = authorizedUntil else { return false }
        return now <= deadline
    }

    mutating func finish() { authorizedUntil = nil }
}

struct DepartureActions {
    let lock: Bool
    let pause: Bool
    let notify: Bool
    let script: Bool

    init(prefs: UserDefaults, locked: Bool?) {
        lock = prefs.bool(forKey: "autoLock") && locked == false
        pause = prefs.bool(forKey: "pauseItunes")
        notify = prefs.bool(forKey: "notifyDeparture")
        script = prefs.bool(forKey: "runDepartureScript")
    }
}

struct RecentEvents {
    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let key: String
        let detail: String?
    }

    private(set) var entries = [Entry]()
    private var lastRequest: TimeInterval?

    mutating func record(_ key: String, detail: String? = nil, date: Date = Date()) {
        entries.insert(Entry(date: date, key: key, detail: detail), at: 0)
        if entries.count > 100 { entries.removeLast() }
    }

    mutating func clear() { entries.removeAll() }

    mutating func requestedLock(at now: TimeInterval) { lastRequest = now }

    // A recent request is evidence of intent only. macOS does not report who locked it.
    mutating func observeLock(at now: TimeInterval) -> Bool {
        defer { lastRequest = nil }
        guard let request = lastRequest else { return false }
        return (0...10).contains(now - request)
    }
}
