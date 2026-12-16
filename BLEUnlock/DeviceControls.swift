import Cocoa

extension AppDelegate {
    var monitorSettings: MonitorSettings { MonitorSettings(prefs: prefs) }
    var thresholds: Thresholds {
        guard let id = focusedDevice else { return Thresholds() }
        return monitorSettings.thresholds(for: id)
    }

    func rawDeviceName(_ id: UUID) -> String? {
        prefs.string(forKey: "name." + id.uuidString) ?? ble.peripheralName(id)
    }

    func deviceRows(includeNearby: Bool = false) -> [DeviceListEntry] {
        var signals = [UUID: Int]()
        var names = [UUID: String]()
        var aliases = [UUID: String]()
        if includeNearby {
            for (id, device) in ble.devices where !ble.ids.contains(id) && device.rssi >= ble.thresholdRSSI {
                signals[id] = device.rssi
                names[id] = device.description
            }
        }
        for id in ble.ids {
            signals[id] = ble.reading(id)?.rssi
            names[id] = rawDeviceName(id)
        }
        for id in Set(ble.ids).union(signals.keys) {
            aliases[id] = prefs.string(forKey: "alias." + id.uuidString)
        }
        return DeviceList.rows(selected: ble.ids, discovered: signals, names: names,
                               aliases: aliases, unknown: t("unknown_device"))
    }

    func deviceDetail(_ id: UUID, lastRSSI: Int?) -> String? {
        guard let row = deviceRows().first(where: { $0.id == id }) else { return nil }
        if let rssi = row.rssi { return row.name + " · \(rssi) dBm" }
        guard let rssi = lastRSSI else { return row.name }
        return row.name + " · " + t("last_signal") + " \(rssi) dBm"
    }

    func showDeviceMenu() {
        ble.startScanning()
        refreshDeviceMenu()
        deviceRefreshTimer?.invalidate()
        let timer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in self?.refreshDeviceMenu() }
        deviceRefreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refreshDeviceMenu() {
        // Freeze the order while pointing at a device, so a signal change cannot move the click.
        let rows = deviceRows(includeNearby: true)
        let frozen = deviceMenu.highlightedItem?.representedObject is UUID
        let current = deviceMenu.items.compactMap { $0.representedObject as? UUID }
        let rebuild = !frozen && current != rows.map(\.id)
        if rebuild { deviceMenu.removeAllItems() }
        if deviceMenu.items.isEmpty {
            deviceMenu.addItem(withTitle: t("scanning"), action: nil, keyEquivalent: "")
        }
        // Still show new discoveries below the highlighted row on the first scan.
        for row in rows where rebuild || !current.contains(row.id) {
            let item = deviceMenu.insertItem(withTitle: row.name, action: #selector(selectDevice),
                                             keyEquivalent: "", at: deviceMenu.numberOfItems - 1)
            item.representedObject = row.id
            item.target = self
        }
        let lookup = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        for item in deviceMenu.items {
            guard let id = item.representedObject as? UUID, let row = lookup[id] else { continue }
            item.state = row.selected ? .on : .off
            item.title = row.name + "   " + (row.rssi.map { "\($0) dBm" } ?? t("not_detected"))
        }
    }

    @objc func selectDevice(item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, !ble.monitoringPaused else { return }
        if ble.ids.contains(id) {
            focusedDevice = id
            return
        }
        guard let device = ble.devices[id], device.rssi >= ble.thresholdRSSI else { return }
        prefs.set(device.description, forKey: "name." + id.uuidString)
        focusedDevice = id
        monitorSettings.ids = ble.ids + [id]
        applyMonitoring()
    }

    @objc func removeFocusedDevice() {
        guard let id = focusedDevice else { return }
        monitorSettings.ids = ble.ids.filter { $0 != id }
        focusedDevice = nil
        applyMonitoring()
    }

    func applyMonitoring() {
        let settings = monitorSettings
        let ids = settings.ids
        if focusedDevice.map(ids.contains) != true { focusedDevice = ids.first }
        wakePolicy.reset()
        previouslyConfirmed = false
        cancelUnlockAttempt(reason: "configuration-change")
        ble.configure(ids, rule: settings.rule, thresholds: settings.thresholds)
        for item in mainMenu.items where item.action == #selector(setGroupRule) {
            item.state = (item.representedObject as? String) == settings.rule.rawValue ? .on : .off
        }
    }

    func changeRule(_ value: GroupRule) {
        guard value != ble.group.rule else { return }
        monitorSettings.rule = value
        applyMonitoring()
    }

    @objc func setGroupRule(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String, let value = GroupRule(rawValue: raw) {
            changeRule(value)
        }
    }

    func changeThresholds(_ values: Thresholds?) {
        guard let id = focusedDevice else { return }
        monitorSettings.save(values, for: id)
        cancelUnlockAttempt(reason: "threshold-change")
        ble.adjust(thresholds, for: id)
    }

    @objc func resetThresholds() { changeThresholds(nil) }

    @objc func setLockRSSI(_ item: NSMenuItem) {
        guard Thresholds.choices.contains(item.tag), item.tag <= thresholds.arrival else { return }
        changeThresholds(Thresholds(departure: item.tag, arrival: thresholds.arrival))
    }

    @objc func setUnlockRSSI(_ item: NSMenuItem) {
        guard Thresholds.choices.contains(item.tag), item.tag >= thresholds.departure else { return }
        changeThresholds(Thresholds(departure: thresholds.departure, arrival: item.tag))
    }
}
