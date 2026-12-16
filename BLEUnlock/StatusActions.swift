// Adapted from KaanErgun, ts1/BLEUnlock PR #199 (8d551bf).
import SwiftUI
import Combine
import CoreBluetooth

extension AppDelegate: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        menuPopover.contentViewController = nil
        // On hosted menu bars, AppKit dismisses on mouse-down before forwarding
        // the same click to our status button. Consume only that toggle.
        if let window = statusItem.button?.window, NSEvent.pressedMouseButtons == 1,
           window.frame.contains(NSEvent.mouseLocation) {
            statusClickDismissal = ProcessInfo.processInfo.systemUptime
        }
    }

    @objc func statusClicked(_ button: NSStatusBarButton) {
        refreshLaunchAtLogin()
        let event = NSApp.currentEvent
        defer { statusClickDismissal = nil }
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            menuPopover.close()
            mainMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
            return
        }
        if let dismissed = statusClickDismissal, event?.type == .leftMouseUp,
           ProcessInfo.processInfo.systemUptime - dismissed < NSEvent.doubleClickInterval { return }
        if menuPopover.isShown {
            menuPopover.close()
            return
        }
        let model = PanelModel(app: self)
        let host = NSHostingController(rootView: StatusPanel(model: model))
        menuPopover.contentViewController = host
        // AppKit otherwise anchors the initial 320 pt hosting view before SwiftUI lays it out.
        menuPopover.contentSize = host.view.fittingSize
        NSApp.activate(ignoringOtherApps: true)
        menuPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if let window = menuPopover.contentViewController?.view.window {
            window.makeKey()
            if event?.type == .leftMouseUp { window.makeFirstResponder(nil) }
        }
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

final class PanelModel: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    unowned let app: AppDelegate

    init(app: AppDelegate) { self.app = app }

    var signal: PanelSignal {
        let ble = app.ble
        return PanelSignal(powered: ble.centralMgr?.state == .poweredOn,
                           selected: ble.monitoredUUID != nil, present: ble.presence,
                           confirmedNear: ble.hasValidSignal, paused: app.pausedUntil != nil,
                           reading: ble.liveReading)
    }

    var deviceName: String {
        guard let uuid = app.ble.monitoredUUID else { return t("panel_choose") }
        return app.prefs.string(forKey: "alias." + uuid.uuidString)
            ?? app.prefs.string(forKey: "name." + uuid.uuidString)
            ?? app.ble.monitoredPeripheral?.name
            ?? t("panel_monitored")
    }

    func renameDevice(_ draft: String) {
        guard let uuid = app.ble.monitoredUUID else { return }
        let name = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        app.prefs.set(name.isEmpty ? nil : name, forKey: "alias." + uuid.uuidString)
        if let device = app.ble.devices[uuid] { app.updateDevice(device: device) }
        objectWillChange.send()
    }

    func pause(minutes: Int) {
        app.pauseMonitoring(for: TimeInterval(minutes * 60))
        objectWillChange.send()
    }

    func pick(_ menu: NSMenu) {
        // Position keyboard-initiated menus inside the panel even if the pointer is elsewhere.
        guard let view = app.menuPopover.contentViewController?.view else { return }
        var point = view.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        if !view.bounds.contains(point) {
            point = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        }
        menu.popUp(positioning: nil, at: point, in: view)
        objectWillChange.send()
    }

    func perform(_ action: () -> Void) {
        app.menuPopover.close()
        action()
    }

    // Keep the existing selectors as the sole writers of defaults and their side effects.
    func binding(_ action: Selector) -> Binding<Bool> {
        let item = app.mainMenu.items.first { $0.action == action }
        return Binding(get: { item?.state == .on }, set: { value in
            guard let item = item, value != (item.state == .on) else { return }
            NSApp.sendAction(action, to: self.app, from: item)
            self.objectWillChange.send()
        })
    }
}
