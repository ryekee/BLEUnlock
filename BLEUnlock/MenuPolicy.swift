// Adapted from KaanErgun, ts1/BLEUnlock PR #199 (8d551bf).
// The BLE monitor initially assumes presence while it waits for the first sample.
// Never display that assumption or the script's last known RSSI as a live reading.
enum PanelSignal: Equatable {
    case paused, unavailable, unconfigured, waiting, lost
    case confirming(Int, samples: Int), monitoring(Int), nearby(Int), away(Int)

    init(powered: Bool, present: Bool, confirmedNear: Bool, paused: Bool,
         requireAll: Bool, readings: [SignalWindow.Reading?]) {
        guard !paused else { self = .paused; return }
        guard powered else { self = .unavailable; return }
        guard !readings.isEmpty else { self = .unconfigured; return }
        // Sample readiness is independent of the threshold and the lock delay.
        // AND needs a complete window for every device. OR can use any complete one.
        let live = readings.compactMap { $0 }
        let ready = live.filter(\.ready)
        let complete = requireAll ? ready.count == live.count : !ready.isEmpty
        let candidates = (complete ? ready : live).map(\.rssi)
        guard !requireAll || live.count == readings.count,
              let rssi = requireAll ? candidates.min() : candidates.max() else {
            self = present ? .waiting : .lost
            return
        }
        guard complete else {
            let counts = live.map(\.count)
            self = .confirming(rssi, samples: (requireAll ? counts.min() : counts.max()) ?? 0)
            return
        }
        // Hysteresis or a single weak observation can block unlock before a departure.
        guard present else { self = .away(rssi); return }
        self = confirmedNear ? .nearby(rssi) : .monitoring(rssi)
    }

    var reading: Int? {
        switch self {
        case .confirming(let value, _), .monitoring(let value), .nearby(let value), .away(let value): return value
        default: return nil
        }
    }

    // Use the same dBm range as the threshold picker. This is not a distance.
    var fraction: Double {
        guard let reading = reading else { return 0 }
        return Double(min(-30, max(-100, reading)) + 100) / 70
    }
}
