// Adapted from KaanErgun, ts1/BLEUnlock PR #199 (8d551bf).
var checks = 0
func check(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
    checks += 1
}

func panel(_ window: SignalWindow, at time: Double = 2, powered: Bool = true,
           selected: Bool = true, present: Bool = true, paused: Bool = false) -> PanelSignal {
    PanelSignal(powered: powered, selected: selected, present: present,
                confirmedNear: window.confirms(-65, at: time), paused: paused,
                reading: window.liveReading(at: time))
}

func samples(_ rssi: Int?) -> SignalWindow {
    var window = SignalWindow()
    if let value = rssi {
        for second in 0...2 { _ = window.record(value, at: Double(second)) }
    }
    return window
}

for present in [false, true] {
    for sample in [nil, 0, 127, -128, -65] as [Int?] {
        let window = samples(sample)
        let offline = panel(window, powered: false, present: present)
        let empty = panel(window, selected: false, present: present)
        let paused = panel(window, present: present, paused: true)
        check(offline == .unavailable && offline.reading == nil, "radio unavailable hides cached RSSI")
        check(empty == .unconfigured && empty.reading == nil, "no selected device")
        check(paused == .paused && paused.reading == nil, "pause hides signal regardless of presence")
        let live = panel(window, present: present)
        if sample == -65 {
            check(live == (present ? .nearby(-65) : .away(-65)), "presence is independent of signal strength")
            check(live.reading == sample && live.fraction == 0.5, "midpoint of dBm scale")
        } else {
            check(live == (present ? .waiting : .lost), "no confirmed sample")
            check(live.reading == nil && live.fraction == 0, "no stale meter")
        }
    }
}
for (sample, expected) in [(-127, 0.0), (-100, 0), (-30, 1), (-1, 1)] {
    let signal = panel(samples(sample))
    check(signal.fraction == expected && signal.reading == sample, "only the meter is clamped")
}

var window = SignalWindow()
check(panel(samples(-90)) == .away(-90), "initial presence must not override weak readings")
_ = window.record(-52, at: 0)
check(panel(window) == .confirming(-52), "first advertisement must not imply nearby")
_ = window.record(-56, at: 1)
check(panel(window) == .confirming(-56), "second sample is still provisional")
_ = window.record(-53, at: 2)
check(panel(window) == .nearby(-53), "show the filtered reading")
var dip = window
_ = dip.record(-90, at: 3)
check(panel(dip, at: 3) == .away(-56), "a strong median alone does not confirm proximity")
check(panel(window, at: 15) == .waiting, "expired signal must disappear before the lock timer fires")
check(panel(window, at: 15, present: false) == .lost, "signal timeout after departure")
_ = window.record(-49, at: 16)
check(panel(window, at: 16) == .confirming(-49), "fresh evidence required after a gap")
print("Menu: \(checks) checks passed")
