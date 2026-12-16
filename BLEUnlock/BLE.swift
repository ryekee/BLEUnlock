import Foundation
import CoreBluetooth

let DeviceInformation = CBUUID(string:"180A")
let ManufacturerName = CBUUID(string:"2A29")
let ModelName = CBUUID(string:"2A24")
let ExposureNotification = CBUUID(string:"FD6F")

func getMACFromUUID(_ uuid: String) -> String? {
    guard let plist = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.Bluetooth.plist") else { return nil }
    guard let cbcache = plist["CoreBluetoothCache"] as? NSDictionary else { return nil }
    guard let device = cbcache[uuid] as? NSDictionary else { return nil }
    return device["DeviceAddress"] as? String
}

func getNameFromMAC(_ mac: String) -> String? {
    guard let plist = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.Bluetooth.plist") else { return nil }
    guard let devcache = plist["DeviceCache"] as? NSDictionary else { return nil }
    guard let device = devcache[mac] as? NSDictionary else { return nil }
    if let name = device["Name"] as? String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed == "" { return nil }
        return trimmed
    }
    return nil
}

class Device: NSObject {
    let uuid : UUID!
    var peripheral : CBPeripheral?
    var manufacture : String?
    var model : String?
    var advData: Data?
    var rssi: Int = 0
    var scanTimer: Timer?
    var macAddr: String?
    var blName: String?
    
    override var description: String {
        get {
            if macAddr == nil || blName == nil {
                if let info = getLEDeviceInfoFromUUID(uuid.description) {
                    blName = info.name ?? blName
                    macAddr = info.macAddr
                }
            }
            if macAddr == nil {
                macAddr = getMACFromUUID(uuid.description)
            }
            if let mac = macAddr {
                if blName == nil {
                    blName = getNameFromMAC(mac)
                }
                if let name = blName {
                    // If it's just "iPhone" or "iPad", there's a chance we can get the model name in the following code
                    if name != "iPhone" && name != "iPad" {
                        return name
                    }
                }
            }
            if let manu = manufacture {
                if let mod = model {
                    if manu == "Apple Inc." && appleDeviceNames[mod] != nil {
                        return appleDeviceNames[mod]!
                    }
                    return String(format: "%@/%@", manu, mod)
                } else {
                    return manu
                }
            }
            if let name = peripheral?.name {
                if name.trimmingCharacters(in: .whitespaces).count != 0 {
                    return name
                }
            }
            if let mod = model {
                return mod
            }
            // iBeacon
            if let adv = advData {
                if adv.count >= 25 {
                    var iBeaconPrefix : [uint16] = [0x004c, 0x01502]
                    if adv[0...3] == Data(bytes: &iBeaconPrefix, count: 4) {
                        let major = uint16(adv[20]) << 8 | uint16(adv[21])
                        let minor = uint16(adv[22]) << 8 | uint16(adv[23])
                        let tx = Int8(bitPattern: adv[24])
                        let distance = pow(10, Double(Int(tx) - rssi)/20.0)
                        let d = String(format:"%.1f", distance)
                        return "iBeacon [\(major), \(minor)] \(d)m"
                    }
                }
            }
            if let name = blName {
                return name
            }
            if let mac = macAddr {
                return mac // better than uuid
            }
            return uuid.description
        }
    }

    init(uuid _uuid: UUID) {
        uuid = _uuid
    }
}

protocol BLEDelegate: AnyObject {
    func updateRSSI()
    func updatePresence(_ change: ProximityGroup.Change)
    func bluetoothPowerWarn()
}

class BLE: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private final class Connection {
        var peripheral: CBPeripheral?
        var polling: Timer?
        var connecting: Timer?
        var lastReadAt: TimeInterval = 0
        var retryAt: TimeInterval = 0
    }

    var centralMgr: CBCentralManager!
    var devices: [UUID: Device] = [:]
    weak var delegate: BLEDelegate?
    private var scanMode = false
    private var connections: [UUID: Connection] = [:]
    private(set) var ids: [UUID] = []
    private(set) var group = ProximityGroup()
    private var deadlineTimer: Timer?
    private var scheduledDeadline: TimeInterval?
    private var powerWarn = true
    private(set) var passiveMode = false
    private(set) var monitoringPaused = false
    var proximityTimeout = 5.0
    var signalTimeout = 60.0
    var thresholdRSSI = -70
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var presence: Bool { group.present }
    var hasValidSignal: Bool {
        !monitoringPaused && centralMgr.state == .poweredOn && group.confirmed(at: now)
    }

    func reading(_ id: UUID) -> (rssi: Int, ready: Bool)? {
        group.members[id]?.signal.liveReading(at: now)
    }

    func isNear(_ id: UUID) -> Bool { group.members[id]?.confirmed(at: now) == true }
    func isActive(_ id: UUID) -> Bool { connections[id]?.polling != nil }
    func peripheralName(_ id: UUID) -> String? { connections[id]?.peripheral?.name }

    private func syncScanning() {
        guard centralMgr.state == .poweredOn else { return }
        // Continue scanning until *every* monitored peripheral has a working RSSI stream.
        let needed = !monitoringPaused && (scanMode || connections.values.contains { $0.polling == nil })
        if needed && !centralMgr.isScanning {
            centralMgr.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else if !needed && centralMgr.isScanning {
            centralMgr.stopScan()
        }
    }

    func startScanning() {
        scanMode = true
        syncScanning()
    }

    func stopScanning() {
        scanMode = false
        syncScanning()
    }

    private func clear(_ link: Connection, cancel: Bool) {
        link.connecting?.invalidate()
        link.connecting = nil
        link.polling?.invalidate()
        link.polling = nil
        let old = link.peripheral
        link.peripheral = nil
        if cancel, let old, centralMgr.state == .poweredOn {
            centralMgr.cancelPeripheralConnection(old)
        }
    }

    func configure(_ ids: [UUID], rule: GroupRule, thresholds: (UUID) -> Thresholds) {
        for (id, link) in connections where !ids.contains(id) {
            clear(link, cancel: true)
            connections.removeValue(forKey: id)
        }
        for id in ids where connections[id] == nil {
            let link = Connection()
            connections[id] = link
            guard let peripheral = devices[id]?.peripheral, centralMgr.state == .poweredOn else { continue }
            if passiveMode || monitoringPaused {
                centralMgr.cancelPeripheralConnection(peripheral)
            } else {
                // The picker may already have connected to query the device name.
                connect(peripheral, link: link)
            }
        }
        self.ids = ids
        group.configure(Dictionary(uniqueKeysWithValues: ids.map { ($0, thresholds($0)) }),
                        rule: rule, now: now, timeout: signalTimeout)
        scheduleDeadline()
        syncScanning()
        delegate?.updateRSSI()
    }

    func adjust(_ thresholds: Thresholds, for id: UUID) {
        group.adjust(thresholds, for: id, at: now, delay: proximityTimeout)
        scheduleDeadline()
        delegate?.updateRSSI()
    }

    func setMonitoringPaused(_ paused: Bool) {
        guard monitoringPaused != paused else { return }
        monitoringPaused = paused
        group.invalidateSignals()
        if paused {
            for link in connections.values { clear(link, cancel: true) }
            deadlineTimer?.invalidate()
        } else {
            resetSignalTimer()
        }
        syncScanning()
        delegate?.updateRSSI()
    }

    func setPassiveMode(_ mode: Bool) {
        guard passiveMode != mode else { return }
        passiveMode = mode
        for link in connections.values { clear(link, cancel: true) }
        group.invalidateSignals()
        scheduleDeadline()
        syncScanning()
        delegate?.updateRSSI()
    }

    func resetSignalTimer() {
        group.resetTimeout(now: now, timeout: signalTimeout)
        scheduleDeadline()
    }

    private func scheduleDeadline() {
        let next = group.deadline
        if deadlineTimer?.isValid == true && scheduledDeadline == next { return }
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        scheduledDeadline = next
        guard !monitoringPaused, let deadline = next else { return }
        let timer = Timer(timeInterval: max(0.01, deadline - now), repeats: false) { [weak self] _ in
            guard let self, !self.monitoringPaused else { return }
            self.deadlineTimer = nil
            let change = self.group.expire(at: self.now)
            self.scheduleDeadline()
            if let change { self.delegate?.updatePresence(change) }
            self.delegate?.updateRSSI()
        }
        deadlineTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            powerWarn = false
            syncScanning()
        } else {
            for link in connections.values { clear(link, cancel: false) }
            group.invalidateSignals()
            // A Bluetooth reset cannot extend an existing loss deadline.
            scheduleDeadline()
            delegate?.updateRSSI()
            if central.state == .poweredOff && powerWarn {
                powerWarn = false
                delegate?.bluetoothPowerWarn()
            }
        }
    }

    private func record(_ rssi: Int, for id: UUID) {
        let change = group.record(rssi, for: id, at: now, delay: proximityTimeout, timeout: signalTimeout)
        scheduleDeadline()
        if let change { delegate?.updatePresence(change) }
        delegate?.updateRSSI()
    }

    private func resetScanTimer(device: Device) {
        device.scanTimer?.invalidate()
        let timer = Timer(timeInterval: signalTimeout, repeats: false) { [weak self, weak device] _ in
            guard let self, let device else { return }
            self.devices.removeValue(forKey: device.uuid)
            if let p = device.peripheral, self.connections[p.identifier] == nil,
               self.centralMgr.state == .poweredOn {
                self.centralMgr.cancelPeripheralConnection(p)
            }
        }
        device.scanTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func connect(_ p: CBPeripheral, link: Connection) {
        guard now >= link.retryAt, link.connecting == nil, p.state != .disconnecting else { return }
        link.peripheral = p
        if p.state == .connected {
            p.delegate = self
            p.readRSSI()
        } else if p.state == .disconnected {
            centralMgr.connect(p, options: nil)
        }
        // Also recover a connection that never returns the initial RSSI.
        let timer = Timer(timeInterval: p.state == .connected ? 10 : 60, repeats: false) { [weak self, weak link] _ in
            guard let self, link?.peripheral == p, link?.polling == nil else { return }
            self.recover(p, cancel: true)
        }
        link.connecting = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let rssi = RSSI.intValue
        let id = peripheral.identifier
        guard !monitoringPaused, central.state == .poweredOn, SignalWindow.isUsable(rssi) else { return }
        if let link = connections[id], link.polling == nil {
            record(rssi, for: id)
            if !passiveMode { connect(peripheral, link: link) }
        }
        guard scanMode,
              (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.contains(ExposureNotification) != true
        else { return }
        if devices[id] == nil {
            guard rssi >= thresholdRSSI else { return }
            let device = Device(uuid: id)
            device.peripheral = peripheral
            device.advData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
            device.blName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
            devices[id] = device
            if connections[id] == nil && !passiveMode { central.connect(peripheral, options: nil) }
        }
        if let device = devices[id] {
            device.rssi = rssi
            resetScanTimer(device: device)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !monitoringPaused, !passiveMode, central.state == .poweredOn else {
            if central.state == .poweredOn { central.cancelPeripheralConnection(peripheral) }
            return
        }
        peripheral.delegate = self
        if let link = connections[peripheral.identifier] {
            link.connecting?.invalidate()
            link.connecting = nil
            connect(peripheral, link: link)
        } else if scanMode {
            peripheral.discoverServices([DeviceInformation])
        } else {
            central.cancelPeripheralConnection(peripheral)
        }
    }

    private func recover(_ peripheral: CBPeripheral, cancel: Bool = false) {
        guard let link = connections[peripheral.identifier], link.peripheral == peripheral else { return }
        clear(link, cancel: cancel)
        link.retryAt = now + 5
        syncScanning()
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        recover(peripheral)
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral, error: Error?) {
        recover(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard let link = connections[peripheral.identifier], link.peripheral == peripheral,
              !monitoringPaused, !passiveMode, centralMgr.state == .poweredOn,
              peripheral.state == .connected else { return }
        guard error == nil && SignalWindow.isUsable(RSSI.intValue) else {
            if link.polling == nil { recover(peripheral, cancel: true) }
            return
        }
        link.connecting?.invalidate()
        link.connecting = nil
        link.lastReadAt = now
        record(RSSI.intValue, for: peripheral.identifier)
        guard link.polling == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self, weak link] _ in
            guard let self, let link, link.peripheral == peripheral else { return }
            if self.now - link.lastReadAt >= 10 || peripheral.state != .connected {
                self.recover(peripheral, cancel: true)
            } else {
                peripheral.readRSSI()
            }
        }
        link.polling = timer
        RunLoop.main.add(timer, forMode: .common)
        syncScanning()
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverServices error: Error?) {
        if let services = peripheral.services {
            for service in services {
                if service.uuid == DeviceInformation {
                    peripheral.discoverCharacteristics([ManufacturerName, ModelName], for: service)
                }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?)
    {
        if let chars = service.characteristics {
            for chara in chars {
                if chara.uuid == ManufacturerName || chara.uuid == ModelName {
                    peripheral.readValue(for:chara)
                }
            }
        }
    }
    
    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?)
    {
        if let value = characteristic.value {
            let str: String? = String(data: value, encoding: .utf8)
            if let s = str {
                if let device = devices[peripheral.identifier] {
                    if characteristic.uuid == ManufacturerName {
                        device.manufacture = s
                    }
                    if characteristic.uuid == ModelName {
                        device.model = s
                    }
                    if device.manufacture != nil && device.model != nil && connections[peripheral.identifier] == nil {
                        centralMgr.cancelPeripheralConnection(peripheral)
                    }
                }
            }
        }
    }
    
    func peripheral(_ peripheral: CBPeripheral,
                    didModifyServices invalidatedServices: [CBService])
    {
        peripheral.discoverServices([DeviceInformation])
    }
    //MARK:CBPeripheralDelegate end -

    override init() {
        super.init()
        centralMgr = CBCentralManager(delegate: self, queue: nil)
    }
}
