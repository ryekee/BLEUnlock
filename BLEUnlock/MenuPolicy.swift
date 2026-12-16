// Adapted from KaanErgun, ts1/BLEUnlock PR #199 (8d551bf).
// The BLE monitor initially assumes presence while it waits for the first sample.
// Never display that assumption or the script's last known RSSI as a live reading.
enum PanelSignal: Equatable {
    case paused, unavailable, unconfigured, waiting, lost
    case confirming(Int), nearby(Int), away(Int)

    init(powered: Bool, selected: Bool, present: Bool, confirmedNear: Bool, paused: Bool,
         reading: (rssi: Int, ready: Bool)?) {
        guard !paused else { self = .paused; return }
        guard powered else { self = .unavailable; return }
        guard selected else { self = .unconfigured; return }
        guard let reading = reading else {
            self = present ? .waiting : .lost
            return
        }
        guard reading.ready else { self = .confirming(reading.rssi); return }
        // Presence starts true and may remain true throughout the lock delay.
        self = present && confirmedNear ? .nearby(reading.rssi) : .away(reading.rssi)
    }

    var reading: Int? {
        switch self {
        case .confirming(let value), .nearby(let value), .away(let value): return value
        default: return nil
        }
    }

    // Use the same dBm range as the threshold picker. This is not a distance.
    var fraction: Double {
        guard let reading = reading else { return 0 }
        return Double(min(-30, max(-100, reading)) + 100) / 70
    }
}
