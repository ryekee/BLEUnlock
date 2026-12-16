import Foundation

var checks = 0
func check(_ value: Bool, _ reason: String) {
    precondition(value, reason)
    checks += 1
}

let phone = UUID(), watch = UUID(), other = UUID()
let settings = [phone: Thresholds(), watch: Thresholds(departure: -72, arrival: -54)]
func makeGroup(_ mode: GroupRule) -> ProximityGroup {
    var group = ProximityGroup()
    group.configure(settings, rule: mode, now: 0, timeout: 30)
    return group
}
@discardableResult
func sample(_ group: inout ProximityGroup, _ id: UUID, _ rssi: Int, _ now: Double) -> ProximityGroup.Change? {
    group.record(rssi, for: id, at: now, delay: 5, timeout: 30)
}
@discardableResult
func nearby(_ group: inout ProximityGroup, _ id: UUID, _ start: Double) -> ProximityGroup.Change? {
    let changes = (0...2).compactMap { sample(&group, id, -45, start + Double($0)) }
    check(changes.count <= 1, "one return for a series of samples")
    return changes.first
}

for mode in [GroupRule.all, .any] {
    let all = mode == .all
    var g = makeGroup(mode)
    check(g.present && !g.confirmed(at: 0), "initial loss timer must not authorize unlock")
    sample(&g, other, -40, 0)
    sample(&g, phone, 127, 1)
    check(g.members.count == 2 && g.deadline == 30, "unknown ID or invalid sample changed state")
    nearby(&g, phone, 1)
    check(g.confirmed(at: 3) == !all, "pending member and valid member")
    for time in 1...3 { sample(&g, watch, -56, Double(time)) }
    check(g.confirmed(at: 3) == !all, "member-specific arrival threshold")
    nearby(&g, watch, 4)
    check(g.confirmed(at: 6), "two near members")
    sample(&g, phone, -95, 7)
    check(g.confirmed(at: 7) == !all, "latest sample must agree before unlocking")
    sample(&g, phone, -95, 8)
    check(g.deadline == 13 && g.expire(at: 12) == nil, "delay")
    sample(&g, phone, -45, 11)
    sample(&g, phone, -45, 12)
    check(g.expire(at: 13) == nil && g.confirmed(at: 13), "temporary dip cancelled")
    sample(&g, phone, -99, 14)
    sample(&g, phone, -99, 15)
    sample(&g, watch, -45, 16)
    check((g.expire(at: 20)?.reason == "away") == all, "weak first device")
    check(g.present == !all && g.confirmed(at: 20) == !all, "one device remains")
    check(g.expire(at: 45) == nil && !g.confirmed(at: 45), "no stale authorization")
    check((g.expire(at: 46)?.reason == "lost") == !all, "exactly one departure")
    check(!g.present && g.deadline == nil && g.expire(at: 80) == nil, "no repeated action")
    check((nearby(&g, phone, 81)?.present == true) == !all, "first return")
    check((nearby(&g, watch, 84)?.present == true) == all, "second return")
    check(g.confirmed(at: 86) && g.present, "confirmed group")
    g.invalidateSignals()
    check(!g.confirmed(at: 86) && g.present, "pause invalidates authorization")
    g.resetTimeout(now: 100, timeout: 30)
    check(g.deadline == 130 && g.expire(at: 129) == nil, "resume starts fresh timeout")
    check(g.expire(at: 130)?.reason == "lost" && !g.present, "simultaneous losses")
    g.configure([:], rule: mode, now: 140, timeout: 30)
    check(!g.confirmed(at: 140) && !g.present && g.deadline == nil, "empty group never authorizes")
}

var g = makeGroup(.all)
nearby(&g, phone, 0)
check(g.expire(at: 30)?.id == watch, "missing member times out independently")
nearby(&g, watch, 31)
check(!g.present, "stale phone must not authorize return")
check(nearby(&g, phone, 34)?.id == phone, "restoring missing evidence")
g.configure(settings, rule: .any, now: 38, timeout: 30)
check(!g.confirmed(at: 38), "rule changes require new samples")
check(g.expire(at: 68)?.reason == "lost", "OR initial timeout")
check(sample(&g, phone, -43, 69) == nil && sample(&g, watch, -43, 69.1) == nil &&
      sample(&g, phone, -43, 69.2) == nil && !g.confirmed(at: 69.2), "never mix samples")

var pending = makeGroup(.any)
nearby(&pending, phone, 0)
for time in 0...6 { sample(&pending, watch, -65, Double(time)) }
sample(&pending, phone, -85, 3)
sample(&pending, phone, -85, 4)
check(pending.expire(at: 9)?.id == phone, "unconfirmed OR member must not keep group present")
check(nearby(&pending, watch, 10)?.present == true, "fresh OR replacement")
let loss = pending.expire(at: 42)
check(loss?.lastRSSI == -45 && loss?.id == watch, "lost edge keeps last sample for history only")
check(!pending.confirmed(at: 42), "history does not authorize unlock")
var editing = makeGroup(.all)
nearby(&editing, phone, 1)
nearby(&editing, watch, 4)
editing.adjust(Thresholds(departure: -79, arrival: -59), for: watch, at: 7, delay: 5)
check(editing.confirmed(at: 7) && editing.deadline == 33, "edit preserves samples and peer timer")
check(editing.expire(at: 33)?.id == phone, "peer loss still occurs")

check(Thresholds.choices == [-95, -90, -85, -80, -75, -70, -65, -60, -55, -50, -45, -40, -35, -30],
      "five dBm options without legacy disable sentinels")
for far in -99 ... -30 {
    for near in far ... -30 {
        let values = Thresholds(departure: far, arrival: near)
        let awayChoices = Thresholds.choices.filter { $0 <= near }
        let nearChoices = Thresholds.choices.filter { $0 >= far }
        precondition(values.next(forDeparture: true, increasing: true) == awayChoices.first { $0 > far })
        precondition(values.next(forDeparture: true, increasing: false) == awayChoices.last { $0 < far })
        precondition(values.next(forDeparture: false, increasing: true) == nearChoices.first { $0 > near })
        precondition(values.next(forDeparture: false, increasing: false) == nearChoices.last { $0 < near })
    }
}
print("5 dBm threshold menus and both step directions verified for all 2485 saved pairs")
let suite = "test.BLEUnlock." + UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
defer { prefs.removePersistentDomain(forName: suite) }
let config = MonitorSettings(prefs: prefs)
prefs.set(phone.uuidString, forKey: "device")
prefs.set(-85, forKey: "lockRSSI")
prefs.set(["lock": -100, "unlock": -66], forKey: "thresholds." + phone.uuidString)
prefs.set(true, forKey: "pauseItunes")
config.prepare()
check(config.ids == [phone] && config.rule == .all, "single-device migration")
check(!prefs.bool(forKey: "autoLock") && !prefs.bool(forKey: "notifyDeparture"), "preserve lock off")
check(prefs.bool(forKey: "requireUserInput") && prefs.bool(forKey: "wakeWithoutUnlocking"), "safe defaults")
check(config.thresholds(for: phone) == Thresholds(departure: -80, arrival: -66), "migrate sentinel")
check(config.thresholds(for: watch) == Thresholds(), "fresh device must not copy previous thresholds")
config.ids = [watch, phone, watch]
config.rule = .any
config.save(Thresholds(departure: -79, arrival: -61), for: watch)
config.prepare()
check(config.ids == [watch, phone] && config.rule == .any, "ordered persistent selection")
check(config.thresholds(for: watch).arrival == -61 && config.thresholds(for: phone).arrival == -66, "preserve prior 1 dBm edits")
config.save(nil, for: watch)
check(config.thresholds(for: watch) == Thresholds() && !prefs.bool(forKey: "autoLock"), "reset independent of actions")
config.ids = []
config.prepare()
check(config.ids.isEmpty, "do not re-import a removed device")
check(prefs.string(forKey: "device") == phone.uuidString &&
      prefs.dictionary(forKey: "thresholds." + phone.uuidString)?["lock"] as? Int == -100, "preserve rollback keys")
check(Thresholds(departure: -100, arrival: -95).arrival == -95, "legacy extreme")
check(Thresholds(departure: -45, arrival: 1).departure == -45, "disabled unlock must not lose lock threshold")
check(Thresholds(departure: -50, arrival: -75) == Thresholds(), "invalid pair")

for mask in 0..<16 {
    prefs.set(mask & 1 != 0, forKey: "autoLock")
    prefs.set(mask & 2 != 0, forKey: "pauseItunes")
    prefs.set(mask & 4 != 0, forKey: "notifyDeparture")
    prefs.set(mask & 8 != 0, forKey: "runDepartureScript")
    for locked in [nil, true, false] as [Bool?] {
        let actions = DepartureActions(prefs: prefs, locked: locked)
        check(actions.lock == (mask & 1 != 0 && locked == false) &&
              actions.pause == (mask & 2 != 0) && actions.notify == (mask & 4 != 0) &&
              actions.script == (mask & 8 != 0), "independent departure actions")
    }
}

let baseline = InputCounts(keys: 44, left: 1, right: 2, other: 0)
for counts in [InputCounts(keys: 45, left: 1, right: 2, other: 0),
               InputCounts(keys: 44, left: 2, right: 2, other: 0),
               InputCounts(keys: 44, left: 1, right: 3, other: 0),
               InputCounts(keys: 44, left: 1, right: 2, other: 1)] {
    var gate = InteractionGate()
    check(!gate.observe(baseline, at: 1, displayAwake: true) && gate.isWaiting, "ignore pre-arrival input")
    check(!gate.observe(baseline, at: 2, displayAwake: true) && !gate.allows(at: 2), "no new interaction")
    var delayed = gate
    check(!delayed.observe(counts, at: 8, displayAwake: true, inputAge: 5), "ignore an old HID event after a polling gap")
    check(!gate.observe(counts, at: 3, displayAwake: false), "display asleep")
    var stale = gate
    check(!stale.observe(counts, at: 300, displayAwake: true), "old sleeping click cannot unlock")
    check(gate.observe(counts, at: 4, displayAwake: true) && gate.allows(at: 5), "new key or click")
    check(!gate.allows(at: 11), "expired consent")
    gate.finish()
    check(!gate.allows(at: 5) && !gate.observe(counts, at: 6, displayAwake: true), "one attempt")
    gate.reset()
    check(!gate.observe(counts, at: 8, displayAwake: true), "re-arm from current counts")
}
let oldSuite = "test.BLEUnlock." + UUID().uuidString
let old = UserDefaults(suiteName: oldSuite)!
defer { old.removePersistentDomain(forName: oldSuite) }
old.set(watch.uuidString, forKey: "device")
old.set(-73, forKey: "lockRSSI")
old.set(1, forKey: "unlockRSSI")
old.set(true, forKey: "wakeOnProximity")
old.set(false, forKey: "wakeWithoutUnlocking")
let migrated = MonitorSettings(prefs: old)
migrated.prepare()
check(!old.bool(forKey: "wakeOnProximity") && old.bool(forKey: "wakeWithoutUnlocking"), "preserve disabled arrivals")
check(migrated.thresholds(for: watch).departure == -73, "legacy global threshold")
old.set(false, forKey: "requireUserInput")
old.set(false, forKey: "wakeWithoutUnlocking")
migrated.prepare()
check(!old.bool(forKey: "requireUserInput") && !old.bool(forKey: "wakeWithoutUnlocking"), "migration runs once")

var log = RecentEvents()
for i in 0...120 { log.record("event_away", detail: String(i)) }
check(log.entries.count == 100 && log.entries.first?.detail == "120" && log.entries.last?.detail == "21", "bounded history")
check(!log.observeLock(at: 5), "external lock")
log.requestedLock(at: 10)
check(log.observeLock(at: 11) && !log.observeLock(at: 12), "request matches only once")
log.requestedLock(at: 20)
check(!log.observeLock(at: 31), "unconfirmed request cannot explain later locks")
log.clear()
check(log.entries.isEmpty, "clear history")
print("Monitoring: \(checks) checks passed")
