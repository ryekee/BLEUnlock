import Foundation

// The same edge and sample checks as a passive advertising stream, with no radio or input.
func replay(lid: LidState, manual: Bool, paused: Bool, sleeping: Bool, enabled: Bool) -> Int {
    var signal = SignalWindow()
    var policy = WakePolicy()
    var wakes = 0
    policy.depart()
    var near = false
    for second in 0..<1080 {
        if paused && second == 2 {
            policy.reset()
            signal = SignalWindow()
            continue
        }
        let sample = second == 0 ? -86 : -45
        guard signal.record(sample, at: Double(second)), !near,
              signal.confirms(-60, at: Double(second)) else { continue }
        near = true
        if policy.arrive(enabled: enabled, displayAsleep: true, systemAsleep: sleeping,
                         manuallyLocked: manual, lid: lid) { wakes += 1 }
    }
    return wakes
}
for lid in [LidState.open, .closed, .unknown] {
    for mask in 0..<16 {
        let count = replay(lid: lid, manual: mask & 1 != 0, paused: mask & 2 != 0,
                           sleeping: mask & 4 != 0, enabled: mask & 8 != 0)
        precondition(count == (lid == .open && mask == 8 ? 1 : 0))
    }
}
print("48 synthetic 18-minute passive signal scenarios passed")
