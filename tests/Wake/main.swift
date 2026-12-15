import Foundation
var count = 0
for lid in [LidState.open, .closed, .unknown] {
    for bits in 0..<16 {
        var policy = WakePolicy()
        func arrive() -> Bool {
            policy.arrive(enabled: bits & 1 != 0, displayAsleep: bits & 2 != 0,
                          systemAsleep: bits & 4 != 0, manuallyLocked: bits & 8 != 0, lid: lid)
        }
        precondition(!arrive())
        policy.depart()
        precondition(arrive() == (bits == 3 && lid == .open))
        for _ in 0..<100 { precondition(!arrive()) }
        policy.depart()
        policy.reset()
        precondition(!arrive())
        count += 1
    }
}
print("Passed \(count) wake scenarios. Current lid: \(LidState.read())")
