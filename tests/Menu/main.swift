// Adapted from KaanErgun, ts1/BLEUnlock PR #199 (8d551bf).
var checks = 0
func check(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
    checks += 1
}

func panel(_ window: SignalWindow, at time: Double = 2, powered: Bool = true,
           selected: Bool = true, present: Bool = true, paused: Bool = false) -> PanelSignal {
    PanelSignal(powered: powered, present: present, confirmedNear: window.confirms(-65, at: time),
                paused: paused, requireAll: true, readings: selected ? [window.liveReading(at: time)] : [])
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
check(panel(samples(-90)) == .monitoring(-90), "initial presence must not override weak readings")
_ = window.record(-52, at: 0)
check(panel(window) == .confirming(-52, samples: 1), "first advertisement must not imply nearby")
_ = window.record(-56, at: 1)
check(panel(window) == .confirming(-56, samples: 2), "second sample is still provisional")
_ = window.record(-53, at: 2)
check(panel(window) == .nearby(-53), "show the filtered reading")
var dip = window
_ = dip.record(-90, at: 3)
check(panel(dip, at: 3) == .monitoring(-56), "a strong median alone does not confirm proximity")
check(panel(window, at: 15) == .waiting, "expired signal must disappear before the lock timer fires")
check(panel(window, at: 15, present: false) == .lost, "signal timeout after departure")
_ = window.record(-49, at: 16)
check(panel(window, at: 16) == .confirming(-49, samples: 1), "fresh evidence required after a gap")
check(panel(window, at: 16, present: false) == .confirming(-49, samples: 1), "a returning device still needs three samples")

func group(_ readings: [SignalWindow.Reading?], all: Bool, near: Bool = false, present: Bool = true) -> PanelSignal {
    PanelSignal(powered: true, present: present, confirmedNear: near, paused: false,
                requireAll: all, readings: readings)
}

var watch = samples(-34)
_ = watch.record(-45, at: 3)
check(group([watch.liveReading(at: 3)], all: true, near: watch.confirms(-40, at: 3)) == .monitoring(-34),
      "a complete window with a strong median and a weak latest sample is not still confirming")
_ = watch.record(-34, at: 4)
check(group([watch.liveReading(at: 4)], all: true, near: watch.confirms(-40, at: 4)) == .nearby(-34),
      "the next strong sample restores the nearby badge")
let strong = SignalWindow.Reading(rssi: -42, count: 3)
let weak = SignalWindow.Reading(rssi: -75, count: 3)
let partial = SignalWindow.Reading(rssi: -34, count: 1)
check(group([strong, partial], all: true) == .confirming(-42, samples: 1), "AND waits for every sample window")
check(group([strong, weak], all: true) == .monitoring(-75), "AND complete but below threshold")
check(group([strong, nil], all: true) == .waiting, "AND missing sample")
check(group([strong, nil], all: true, present: false) == .lost, "AND timed out")
check(group([strong, partial], all: false, near: true) == .nearby(-42), "OR prefers a ready device")
check(group([weak, partial], all: false) == .monitoring(-75), "OR ready device misses threshold")
check(group([partial, nil], all: false) == .confirming(-34, samples: 1), "OR no ready device")
check(group([strong, nil], all: false, near: true) == .nearby(-42), "OR tolerates a missing device")
check(group([nil, nil], all: false) == .waiting, "OR no live devices")
check(group([weak], all: true, present: false) == .away(-75), "only an actual departure shows away")
check(group([partial, window.liveReading(at: 16)], all: false) == .confirming(-34, samples: 1), "incomplete OR progress")
print("Menu: \(checks) checks passed")
