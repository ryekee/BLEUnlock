import Foundation

/// Three recent, independent observations. Median rejects a single spike or dip.
/// The newest observation must also agree before authorizing a proximity action.
struct SignalWindow {
    static let requiredSamples = 3
    struct Reading {
        let rssi: Int
        let count: Int
        var ready: Bool { count == SignalWindow.requiredSamples }
    }

    private var values = [Int]()
    private var lastSample: TimeInterval?
    private let lifetime: TimeInterval = 12

    static func isUsable(_ rssi: Int) -> Bool {
        (-127 ... -1).contains(rssi)
    }

    mutating func record(_ rssi: Int, at now: TimeInterval) -> Bool {
        guard Self.isUsable(rssi) else { return false }
        if let last = lastSample, now >= last, now - last < 0.15 { return false }
        if !fresh(at: now) { values.removeAll(keepingCapacity: true) }
        lastSample = now
        if values.count == Self.requiredSamples { values.removeFirst() }
        values.append(rssi)
        return true
    }

    private func fresh(at now: TimeInterval) -> Bool {
        guard let last = lastSample else { return false }
        return now >= last && now - last <= lifetime
    }

    var estimate: Int? {
        guard values.count == Self.requiredSamples else { return values.last }
        return values.sorted()[1]
    }

    /// The panel may still be open after samples expire but before the lock timeout.
    func liveReading(at now: TimeInterval) -> Reading? {
        guard fresh(at: now), let value = estimate else { return nil }
        return Reading(rssi: value, count: values.count)
    }

    func confirms(_ threshold: Int, at now: TimeInterval) -> Bool {
        guard fresh(at: now), values.count == Self.requiredSamples,
              let last = values.last, let median = estimate else { return false }
        return last >= threshold && median >= threshold
    }
}
