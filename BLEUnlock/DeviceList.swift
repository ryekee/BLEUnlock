import Foundation

struct DeviceListEntry: Identifiable {
    let id: UUID
    let name: String
    let rssi: Int?
    let selected: Bool
}

enum DeviceList {
    static func rows(selected: [UUID], discovered: [UUID: Int], names: [UUID: String],
                     aliases: [UUID: String], unknown: String) -> [DeviceListEntry] {
        var pinned = Set<UUID>()
        let monitored = selected.filter { pinned.insert($0).inserted }
        let nearby = discovered.filter { !pinned.contains($0.key) }.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return $0.key.uuidString < $1.key.uuidString
        }
        let ids = monitored + nearby.map(\.key)
        var labels = Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, usableName(aliases[id]) ?? usableName(names[id]) ?? unknown)
        })

        // Keep the identifier separate from the saved alias. A name is never a device identity.
        let groups = Dictionary(grouping: ids) { labels[$0]!.lowercased() }
        for (name, group) in groups where group.count > 1 || name == unknown.lowercased() {
            let codes = group.map { $0.uuidString.replacingOccurrences(of: "-", with: "") }
            var tags = codes.map { String($0.prefix(4)) }
            for extra in stride(from: 2, through: 28, by: 2) {
                // An advertised name can already look like one of our short labels.
                if Set(tags).count == group.count,
                   tags.allSatisfy({ groups["\(name) · \($0.lowercased())"] == nil }) { break }
                tags = codes.map { String($0.prefix(4) + $0.suffix(extra)) }
            }
            for (id, tag) in zip(group, tags) {
                labels[id]! += " · \(tag)"
            }
        }
        return ids.map { id in
            DeviceListEntry(id: id, name: labels[id]!, rssi: discovered[id], selected: pinned.contains(id))
        }
    }

    private static func usableName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let name = raw.split { $0.isWhitespace || $0 == "\0" }.joined(separator: " ")
        switch name.lowercased() {
        case "", "n/a", "unknown", "<unknown>", "(unknown)", "unknown device", "unnamed",
             "unnamed device", "no name", "null", "(null)", "nil":
            return nil
        default:
            break
        }
        // CoreBluetooth and the local Bluetooth cache can supply addresses in place of names.
        let compact = name.filter { $0 != ":" && $0 != "-" }
        if (compact.count == 12 || compact.count == 32) && compact.allSatisfy(\.isHexDigit) { return nil }
        return name
    }
}
