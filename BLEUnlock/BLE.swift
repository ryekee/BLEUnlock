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
                    blName = info.name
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

protocol BLEDelegate {
    func newDevice(device: Device)
    func updateDevice(device: Device)
    func removeDevice(device: Device)
    func updateRSSI(rssi: Int?, active: Bool)
    func updatePresence(presence: Bool, reason: String)
    func bluetoothPowerWarn()
}

class BLE: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let UNLOCK_DISABLED = 1
    let LOCK_DISABLED = -100
    var centralMgr : CBCentralManager!
    var devices : [UUID : Device] = [:]
    var delegate: BLEDelegate?
    var scanMode = false
    var monitoredUUID: UUID?
    var monitoredPeripheral: CBPeripheral?
    var proximityTimer : Timer?
    var signalTimer: Timer?
    var presence = false
    var lockRSSI = -80
    var unlockRSSI = -60
    var proximityTimeout = 5.0
    var signalTimeout = 60.0
    var lastReadAt = 0.0
    var powerWarn = true
    var passiveMode = false
    var thresholdRSSI = -70
    private var signal = SignalWindow()
    private var reconnectAfter: TimeInterval = 0
    private(set) var monitoringPaused = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var nearThreshold: Int { unlockRSSI == UNLOCK_DISABLED ? lockRSSI : unlockRSSI }
    var liveReading: (rssi: Int, ready: Bool)? { signal.liveReading(at: now) }
    var hasValidSignal: Bool {
        !monitoringPaused && centralMgr.state == .poweredOn && signal.confirms(nearThreshold, at: now)
    }
    var activeModeTimer : Timer? = nil
    var connectionTimer : Timer? = nil

    func scanForPeripherals() {
        guard !monitoringPaused, centralMgr.state == .poweredOn, !centralMgr.isScanning else { return }
        centralMgr.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        //print("Start scanning")
    }

    func startScanning() {
        scanMode = true
        scanForPeripherals()
    }

    func stopScanning() {
        scanMode = false
        if activeModeTimer != nil {
            centralMgr.stopScan()
        }
    }

    private func clearConnection(cancel: Bool) {
        connectionTimer?.invalidate()
        connectionTimer = nil
        activeModeTimer?.invalidate()
        activeModeTimer = nil
        let old = monitoredPeripheral
        monitoredPeripheral = nil
        if cancel, let old = old, centralMgr.state == .poweredOn {
            centralMgr.cancelPeripheralConnection(old)
        }
    }

    private func resetEvidence() {
        signal = SignalWindow()
        proximityTimer?.invalidate()
        proximityTimer = nil
        delegate?.updateRSSI(rssi: nil, active: false)
    }

    func setMonitoringPaused(_ paused: Bool) {
        guard monitoringPaused != paused else { return }
        monitoringPaused = paused
        resetEvidence()
        if paused {
            signalTimer?.invalidate()
            signalTimer = nil
            clearConnection(cancel: true)
            if centralMgr.isScanning { centralMgr.stopScan() }
        } else {
            resetSignalTimer()
            scanForPeripherals()
        }
    }

    func setPassiveMode(_ mode: Bool) {
        guard passiveMode != mode else { return }
        passiveMode = mode
        clearConnection(cancel: true)
        resetEvidence()
        scanForPeripherals()
    }

    func startMonitor(uuid: UUID) {
        clearConnection(cancel: true)
        monitoredUUID = uuid
        reconnectAfter = 0
        resetEvidence()
        // Preserve initial lock-on-loss behavior without granting unlock authority.
        presence = true
        resetSignalTimer()
        scanForPeripherals()
    }

    func resetSignalTimer() {
        signalTimer?.invalidate()
        guard !monitoringPaused, monitoredUUID != nil else { return }
        let timer = Timer(timeInterval: signalTimeout, repeats: false) { [weak self] _ in
            guard let self = self, !self.monitoringPaused else { return }
            self.signalTimer = nil
            self.resetEvidence()
            if self.presence {
                self.presence = false
                self.delegate?.updatePresence(presence: false, reason: "lost")
            }
        }
        signalTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            powerWarn = false
            scanForPeripherals()
        } else {
            clearConnection(cancel: false)
            resetEvidence()
            // Keep the existing loss deadline, including during a Bluetooth reset.
            if central.state == .poweredOff && powerWarn {
                powerWarn = false
                delegate?.bluetoothPowerWarn()
            }
        }
    }

    func updateMonitoredPeripheral(_ rssi: Int) {
        guard !monitoringPaused, signal.record(rssi, at: now),
              let estimate = signal.estimate else { return }
        resetSignalTimer()
        delegate?.updateRSSI(rssi: estimate, active: activeModeTimer != nil)
        if !presence && hasValidSignal {
            presence = true
            delegate?.updatePresence(presence: true, reason: "close")
        }
        let awayThreshold = lockRSSI == LOCK_DISABLED ? unlockRSSI : lockRSSI
        if estimate >= awayThreshold {
            proximityTimer?.invalidate()
            proximityTimer = nil
        } else if presence && proximityTimer == nil {
            let timer = Timer(timeInterval: proximityTimeout, repeats: false) { [weak self] _ in
                guard let self = self, !self.monitoringPaused else { return }
                self.proximityTimer = nil
                self.presence = false
                self.delegate?.updatePresence(presence: false, reason: "away")
            }
            proximityTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func resetScanTimer(device: Device) {
        device.scanTimer?.invalidate()
        device.scanTimer = Timer.scheduledTimer(withTimeInterval: signalTimeout, repeats: false, block: { _ in
            self.delegate?.removeDevice(device: device)
            if let p = device.peripheral, p != self.monitoredPeripheral, self.centralMgr.state == .poweredOn {
                self.centralMgr.cancelPeripheralConnection(p)
            }
            self.devices.removeValue(forKey: device.uuid)
        })
        if let timer = device.scanTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func connectMonitoredPeripheral() {
        guard now >= reconnectAfter, let p = monitoredPeripheral else { return }

        if p.state == .connected {
            p.delegate = self
            p.readRSSI()
            return
        }
        guard p.state == .disconnected else { return }
        print("Connecting")
        centralMgr.connect(p, options: nil)
        connectionTimer?.invalidate()
        connectionTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false, block: { _ in
            if p.state == .connecting {
                print("Connection timeout")
                self.centralMgr.cancelPeripheralConnection(p)
            }
        })
        RunLoop.main.add(connectionTimer!, forMode: .common)
    }

    //MARK:- CBCentralManagerDelegate start

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String : Any],
                        rssi RSSI: NSNumber)
    {
        let rssi = RSSI.intValue
        guard !monitoringPaused, central.state == .poweredOn, SignalWindow.isUsable(rssi) else { return }
        if peripheral.identifier == monitoredUUID && activeModeTimer == nil {
            monitoredPeripheral = peripheral
            updateMonitoredPeripheral(rssi)
            if !passiveMode { connectMonitoredPeripheral() }
        }

        if (scanMode) {
            if let uuids = advertisementData["kCBAdvDataServiceUUIDs"] as? [CBUUID] {
                for uuid in uuids {
                    if uuid == ExposureNotification {
                        //print("Device \(peripheral.identifier) Exposure Notification")
                        return
                    }
                }
            }
            let dev = devices[peripheral.identifier]
            var device: Device
            if (dev == nil) {
                device = Device(uuid: peripheral.identifier)
                if (rssi >= thresholdRSSI) {
                    device.peripheral = peripheral
                    device.rssi = rssi
                    device.advData = advertisementData["kCBAdvDataManufacturerData"] as? Data
                    devices[peripheral.identifier] = device
                    if peripheral != monitoredPeripheral { central.connect(peripheral, options: nil) }
                    delegate?.newDevice(device: device)
                }
            } else {
                device = dev!
                device.rssi = rssi
                delegate?.updateDevice(device: device)
            }
            if devices[peripheral.identifier] != nil { resetScanTimer(device: device) }
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didConnect peripheral: CBPeripheral)
    {
        guard !monitoringPaused, central.state == .poweredOn else {
            if central.state == .poweredOn { central.cancelPeripheralConnection(peripheral) }
            return
        }
        peripheral.delegate = self
        if scanMode {
            peripheral.discoverServices([DeviceInformation])
        }
        if peripheral == monitoredPeripheral && !passiveMode {
            print("Connected")
            connectionTimer?.invalidate()
            connectionTimer = nil
            peripheral.readRSSI()
        }
    }

    private func recover(_ peripheral: CBPeripheral, cancel: Bool = false) {
        guard peripheral == monitoredPeripheral else { return }
        clearConnection(cancel: cancel)
        reconnectAfter = now + 5
        // Do not extend the signal-loss deadline on repeated connection failures.
        scanForPeripherals()
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        recover(peripheral)
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral, error: Error?) {
        recover(peripheral)
    }

    //MARK:CBCentralManagerDelegate end -
    
    //MARK:- CBPeripheralDelegate start

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard peripheral == monitoredPeripheral, !monitoringPaused, !passiveMode,
              centralMgr.state == .poweredOn, peripheral.state == .connected else { return }
        if error == nil && SignalWindow.isUsable(RSSI.intValue) {
            lastReadAt = now
            updateMonitoredPeripheral(RSSI.intValue)
        }
        guard activeModeTimer == nil else { return }
        // Keep scanning until a connected read succeeds.
        guard error == nil, SignalWindow.isUsable(RSSI.intValue) else {
            recover(peripheral, cancel: true)
            return
        }
        if !scanMode { centralMgr.stopScan() }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            guard let self = self, self.monitoredPeripheral == peripheral else { return }
            if self.now - self.lastReadAt >= 10 || peripheral.state != .connected {
                self.recover(peripheral, cancel: true)
            } else {
                peripheral.readRSSI()
            }
        }
        activeModeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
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
                        delegate?.updateDevice(device: device)
                    }
                    if characteristic.uuid == ModelName {
                        device.model = s
                        delegate?.updateDevice(device: device)
                    }
                    if device.manufacture != nil && device.model != nil && device.peripheral != monitoredPeripheral {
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
