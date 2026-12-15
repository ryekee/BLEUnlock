import AppKit
import CoreBluetooth

extension AppDelegate {
    func deviceName(for uuid: UUID) -> String {
        prefs.string(forKey: "alias." + uuid.uuidString) ?? prefs.string(forKey: "name." + uuid.uuidString) ?? ble.monitoredPeripheral?.name ?? t("device")
    }

    @objc func statusClicked(_ button: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            panel.close()
            showClassicMenu()
            return
        }
        panel.toggle(from: button, snapshot: { [unowned self] in
            StatusPanel.Snapshot(name: ble.monitoredUUID.map(deviceName), rssi: ble.estimatedRSSI,
                lockRSSI: ble.lockRSSI, unlockRSSI: ble.unlockRSSI, nearby: ble.presence && ble.hasValidSignal,
                pausedUntil: pausedUntil, bluetoothOn: ble.centralMgr?.state == .poweredOn, passive: ble.passiveMode)
        }, rename: { [weak self] name in
            guard let self = self, let uuid = self.ble.monitoredUUID else { return }
            self.prefs.set(name.isEmpty ? nil : name, forKey: "alias." + uuid.uuidString)
            if let device = self.ble.devices[uuid] { self.updateDevice(device: device) }
        }, pause: { [weak self] in self?.pauseMonitoring(for: $0) },
        settings: { [weak self] in self?.showClassicMenu() }, lock: { [weak self] in self?.lockNow() })
    }

    func showClassicMenu() {
        guard let button = statusItem.button else { return }
        mainMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
    }

    func pauseMonitoring(for seconds: TimeInterval) {
        pauseTimer?.invalidate()
        pauseTimer = nil
        cancelUnlockAttempt(reason: "pause-change")
        wakePolicy.reset()
        pausedUntil = seconds > 0 ? Date().addingTimeInterval(seconds) : nil
        ble.setMonitoringPaused(seconds > 0 || systemSleep)
        statusItem.button?.appearsDisabled = seconds > 0
        if let end = pausedUntil {
            let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
                self?.pauseMonitoring(for: 0)
            }
            pauseTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }
}
