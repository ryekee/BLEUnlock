import Foundation

var checks = 0
func check(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
    checks += 1
}

let a = UUID(uuidString: "AAAA1111-0000-0000-0000-000000000001")!
let b = UUID(uuidString: "AAAA1111-0000-0000-0000-000000000002")!
let c = UUID(uuidString: "CCCC3333-0000-0000-0000-000000000003")!
let d = UUID(uuidString: "DDDD4444-0000-0000-0000-000000000004")!
let e = UUID(uuidString: "EEEE5555-0000-0000-0000-000000000005")!
let fallback = "未命名设备"

let rows = DeviceList.rows(selected: [d, b, d], discovered: [a: -42, b: -89, c: -42, e: -31],
                           names: [d: "  Phone  ", b: "iPhone", a: "iphone", c: "Watch", e: "Pods"],
                           aliases: [d: "  我的手机\n", c: "  ", e: "My Pods"], unknown: fallback)
check(rows.map(\.id) == [d, b, e, a, c], "pin in user order then sort by signal and UUID")
check(rows.map(\.selected) == [true, true, false, false, false], "each selected UUID occurs once")
check(rows.map(\.rssi) == [nil, -89, -31, -42, -42], "no fabricated RSSI for disconnected selection")
check(rows.map(\.name) == ["我的手机", "iPhone · AAAA02", "My Pods", "iphone · AAAA01", "Watch"],
      "trim aliases, ignore empty aliases, and extend colliding tags")

let twins = DeviceList.rows(selected: [a], discovered: [c: -40], names: [a: "Watch", c: "Phone"],
                            aliases: [c: "Watch"], unknown: fallback)
check(twins.map(\.name) == ["Watch · AAAA", "Watch · CCCC"], "aliases and offline names can collide")
let lookAlike = DeviceList.rows(selected: [a, c, d], discovered: [:],
                                names: [a: "Watch", c: "Watch", d: "Watch · AAAA"], aliases: [:], unknown: fallback)
check(Set(lookAlike.map(\.name)).count == 3, "an existing name must not be confused with a generated label")
let anonymous = DeviceList.rows(selected: [b], discovered: [a: -27], names: [:], aliases: [:], unknown: fallback)
check(anonymous.map(\.name) == ["未命名设备 · AAAA02", "未命名设备 · AAAA01"], "distinguish unnamed devices")

for placeholder in ["", " \t ", "n/A", " Unknown ", "unknown device", "<unknown>", "(null)", "\0",
                    a.uuidString, "1A:B2:C3:D4:E5:F6", "1a-b2-c3-d4-e5-f6", "1AB2C3D4E5F6"] {
    let list = DeviceList.rows(selected: [], discovered: [a: -30], names: [a: placeholder],
                               aliases: [:], unknown: fallback)
    check(list.count == 1 && list[0].name == "未命名设备 · AAAA", "replace placeholders and identifiers")
}
let empty = DeviceList.rows(selected: [], discovered: [:], names: [a: "old phone"],
                            aliases: [b: "my phone"], unknown: fallback)
check(empty.isEmpty, "previously detected devices must not linger")
print("Device list: \(checks) checks passed")
