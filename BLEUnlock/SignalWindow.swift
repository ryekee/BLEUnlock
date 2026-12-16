import Foundation

/// Three recent, independent observations. Median rejects a single spike or dip.
/// The newest observation must also agree before authorizing a proximity action.
struct SignalWindow {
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
        if values.count == 3 { values.removeFirst() }
        values.append(rssi)
        return true
    }

    private func fresh(at now: TimeInterval) -> Bool {
        guard let last = lastSample else { return false }
        return now >= last && now - last <= lifetime
    }

    var estimate: Int? {
        guard values.count == 3 else { return values.last }
        return values.sorted()[1]
    }

    /// The panel may still be open after samples expire but before the lock timeout.
    func liveReading(at now: TimeInterval) -> (rssi: Int, ready: Bool)? {
        guard fresh(at: now), let value = estimate else { return nil }
        return (value, values.count == 3)
    }

    func confirms(_ threshold: Int, at now: TimeInterval) -> Bool {
        guard fresh(at: now), values.count == 3,
              let last = values.last, let median = estimate else { return false }
        return last >= threshold && median >= threshold
    }
}
