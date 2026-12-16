import Foundation

enum GroupRule: String {
    case all, any

    func matches<S: Collection>(_ devices: S, _ test: (S.Element) -> Bool) -> Bool {
        guard !devices.isEmpty else { return false }
        return self == .all ? devices.allSatisfy(test) : devices.contains(where: test)
    }
}

struct Thresholds: Equatable {
    // Build 800 allowed 1 dBm edits. Preserve those values until the user adjusts them.
    private static let range = -99 ... -30
    static let choices = Array(stride(from: -95, through: -30, by: 5))
    let departure: Int
    let arrival: Int

    func next(forDeparture: Bool, increasing: Bool) -> Int? {
        let value = forDeparture ? departure : arrival
        let next = increasing ? Self.choices.first { $0 > value } : Self.choices.last { $0 < value }
        guard let next, forDeparture ? next <= arrival : next >= departure else { return nil }
        return next
    }

    init(departure: Int = -80, arrival: Int = -60) {
        // In older builds -100 and 1 doubled as action switches.
        let far = Self.range.contains(departure) ? departure : min(-80, arrival)
        let near = Self.range.contains(arrival) ? arrival : max(-60, departure)
        if Self.range.contains(far), Self.range.contains(near), far <= near {
            self.departure = far
            self.arrival = near
        } else {
            self.departure = -80
            self.arrival = -60
        }
    }
}

struct MonitorSettings {
    let prefs: UserDefaults

    var ids: [UUID] {
        get {
            var seen = Set<UUID>()
            return (prefs.stringArray(forKey: "monitoredDevices") ?? [])
                .compactMap { UUID(uuidString: $0) }.filter { seen.insert($0).inserted }
        }
        nonmutating set {
            prefs.set(newValue.map(\.uuidString), forKey: "monitoredDevices")
        }
    }

    var rule: GroupRule {
        get { GroupRule(rawValue: prefs.string(forKey: "groupRule") ?? "") ?? .all }
        nonmutating set { prefs.set(newValue.rawValue, forKey: "groupRule") }
    }

    func thresholds(for id: UUID) -> Thresholds {
        // Keep 799's device and disabled sentinels intact for rollback.
        let saved = prefs.dictionary(forKey: "proximity." + id.uuidString)
            ?? prefs.dictionary(forKey: "thresholds." + id.uuidString)
        guard let pair = saved as? [String: Int],
              let lock = pair["lock"], let unlock = pair["unlock"] else { return Thresholds() }
        return Thresholds(departure: lock, arrival: unlock)
    }

    func save(_ values: Thresholds?, for id: UUID) {
        // An empty override restores built-in defaults even when a legacy entry exists.
        prefs.set(values.map { ["lock": $0.departure, "unlock": $0.arrival] } ?? [:],
                  forKey: "proximity." + id.uuidString)
    }

    func prepare() {
        prefs.register(defaults: ["wakeWithoutUnlocking": true, "requireUserInput": true,
                                  "autoLock": true, "notifyDeparture": true])
        guard prefs.object(forKey: "monitoredDevices") == nil else { return }
        let id = prefs.string(forKey: "device").flatMap(UUID.init(uuidString:))
        let pair = id.flatMap { prefs.dictionary(forKey: "thresholds." + $0.uuidString) as? [String: Int] }
        let far = pair?["lock"] ?? prefs.object(forKey: "lockRSSI") as? Int ?? -80
        let near = pair?["unlock"] ?? prefs.object(forKey: "unlockRSSI") as? Int ?? -60
        prefs.set(far != -100, forKey: "autoLock")
        prefs.set(far != -100, forKey: "notifyDeparture")
        if near == 1 {
            prefs.set(true, forKey: "wakeWithoutUnlocking")
            prefs.set(false, forKey: "wakeOnProximity")
        }
        if let id { save(Thresholds(departure: far, arrival: near), for: id) }
        ids = id.map { [$0] } ?? []
    }
}

/// Presence tolerates short gaps for locking. Unlock always requires fresh, confirmed samples.
struct ProximityGroup {
    struct Change: Equatable {
        let id: UUID
        let reason: String
        let lastRSSI: Int?
        var present: Bool { reason == "close" }
    }

    struct Member {
        var thresholds: Thresholds
        var seenNearby = false
        var signal = SignalWindow()
        var away = false
        var weakUntil: TimeInterval?
        var lostAt: TimeInterval?
        var deadline: TimeInterval? { [weakUntil, lostAt].compactMap { $0 }.min() }

        func confirmed(at now: TimeInterval) -> Bool {
            !away && signal.confirms(thresholds.arrival, at: now)
        }
    }

    private(set) var members = [UUID: Member]()
    private(set) var rule = GroupRule.all
    private(set) var present = false
    var deadline: TimeInterval? { members.values.compactMap(\.deadline).min() }

    func confirmed(at now: TimeInterval) -> Bool {
        rule.matches(members.values) { $0.confirmed(at: now) }
    }

    mutating func configure(_ values: [UUID: Thresholds], rule: GroupRule,
                            now: TimeInterval, timeout: TimeInterval) {
        self.rule = rule
        members = values.mapValues { Member(thresholds: $0, lostAt: now + timeout) }
        // Start a loss deadline for an absent device, without granting it unlock authority.
        present = !members.isEmpty
    }

    mutating func adjust(_ values: Thresholds, for id: UUID, at now: TimeInterval, delay: TimeInterval) {
        guard var item = members[id] else { return }
        item.thresholds = values
        if let estimate = item.signal.estimate, estimate < values.departure, !item.away {
            if item.weakUntil == nil && item.signal.liveReading(at: now) != nil { item.weakUntil = now + delay }
        } else {
            item.weakUntil = nil
        }
        members[id] = item
    }

    mutating func invalidateSignals() {
        for id in members.keys {
            members[id]?.signal = SignalWindow()
            members[id]?.weakUntil = nil
        }
    }

    mutating func resetTimeout(now: TimeInterval, timeout: TimeInterval) {
        for id in members.keys {
            members[id]?.lostAt = now + timeout
        }
    }

    mutating func record(_ rssi: Int, for id: UUID, at now: TimeInterval,
                         delay: TimeInterval, timeout: TimeInterval) -> Change? {
        guard var item = members[id], item.signal.record(rssi, at: now),
              let estimate = item.signal.estimate else { return nil }
        item.lostAt = now + timeout
        if item.signal.confirms(item.thresholds.arrival, at: now) {
            item.away = false
            item.seenNearby = true
        }
        if estimate >= item.thresholds.departure {
            item.weakUntil = nil
        } else if !item.away && item.weakUntil == nil {
            item.weakUntil = now + delay
        }
        members[id] = item
        guard !present, confirmed(at: now) else { return nil }
        present = true
        return Change(id: id, reason: "close", lastRSSI: estimate)
    }

    mutating func expire(at now: TimeInterval) -> Change? {
        var change: Change?
        for id in members.keys {
            guard var item = members[id], let deadline = item.deadline, deadline <= now else { continue }
            let lastRSSI = item.signal.estimate
            let lost = item.lostAt == deadline
            if let loss = item.lostAt, loss <= now {
                item.signal = SignalWindow()
                item.lostAt = nil
            }
            item.weakUntil = nil
            item.away = true
            members[id] = item
            // During OR monitoring an unconfirmed peer cannot keep a known departure alive.
            let requireSeen = rule == .any && members.values.contains(where: \.seenNearby)
            if present && !rule.matches(members.values, { !$0.away && (!requireSeen || $0.seenNearby) }) {
                present = false
                change = Change(id: id, reason: lost ? "lost" : "away", lastRSSI: lastRSSI)
            }
        }
        return change
    }
}
