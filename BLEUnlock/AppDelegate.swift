import Cocoa
import Quartz
import ServiceManagement
import os.log

func t(_ key: String) -> String {
    return NSLocalizedString(key, comment: "")
}

@NSApplicationMain
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation, NSUserNotificationCenterDelegate, BLEDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let ble = BLE()
    let mainMenu = NSMenu()
    let deviceMenu = NSMenu()
    let lockRSSIMenu = NSMenu()
    let unlockRSSIMenu = NSMenu()
    let timeoutMenu = NSMenu()
    let lockDelayMenu = NSMenu()
    var focusedDevice: UUID?
    var deviceRefreshTimer: Timer?
    var events = RecentEvents()
    private var interaction = InteractionGate()
    var monitorMenuItem : NSMenuItem?
    let prefs = UserDefaults.standard
    var displaySleep = false
    var systemSleep = false
    var connected = false
    var userNotification: NSUserNotification?
    let playback = PlaybackController()
    let menuPopover = NSPopover()
    var statusClickDismissal: TimeInterval?
    var pauseTimer: Timer?
    var pausedUntil: Date?
    var aboutBox: AboutBox? = nil
    var wakePolicy = WakePolicy()
    var systemWakeTimer: Timer?
    var previouslyConfirmed = false
    var manualLock = false
    var unlockedAt = 0.0
    var inScreensaver = false
    var lastRSSI: Int? = nil
    var unlockTimer: Timer?
    var unlockSubmissionAt: TimeInterval?
    var unlockAttemptInProgress = false
    var unlockGeneration: UInt = 0
    var screenStateTimer: Timer?
    var lastScreenLocked: Bool?
    var lastUnlockHandledAt = 0.0
    private let unlockLogger = OSLog(subsystem: "jp.sone.BLEUnlock", category: "Unlock")
    private var lastDiagnosticScreenState: String?
    private var lastDiagnosticSnapshotAt = 0.0

    func menuWillOpen(_ menu: NSMenu) {
        if menu == deviceMenu {
            showDeviceMenu()
        } else if menu == lockRSSIMenu {
            for item in menu.items {
                if item.tag == thresholds.departure {
                    item.state = .on
                } else {
                    item.state = .off
                }
            }
        } else if menu == unlockRSSIMenu {
            for item in menu.items {
                if item.tag == thresholds.arrival {
                    item.state = .on
                } else {
                    item.state = .off
                }
            }
        } else if menu == timeoutMenu {
            for item in menu.items {
                if item.tag == Int(ble.signalTimeout) {
                    item.state = .on
                } else {
                    item.state = .off
                }
            }
        } else if menu == lockDelayMenu {
            for item in menu.items {
                if item.tag == Int(ble.proximityTimeout) {
                    item.state = .on
                } else {
                    item.state = .off
                }
            }
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(removeFocusedDevice) {
            let name = deviceRows().first { $0.id == focusedDevice }?.name
            menuItem.title = t("remove_device") + (name.map { " · " + $0 } ?? "")
            return name != nil
        }
        if menuItem.action == #selector(resetThresholds) { return focusedDevice != nil && thresholds != Thresholds() }
        if menuItem.action == #selector(toggleSleepDisplay) { return !prefs.bool(forKey: "screensaver") }
        if menuItem.action == #selector(setGroupRule) { return ble.ids.count > 1 }
        if menuItem.action == #selector(toggleRequireInput) { return !prefs.bool(forKey: "wakeWithoutUnlocking") }
        if menuItem.menu == lockRSSIMenu {
            return focusedDevice != nil && menuItem.tag <= thresholds.arrival
        } else if menuItem.menu == unlockRSSIMenu {
            return focusedDevice != nil && menuItem.tag >= thresholds.departure
        }
        return true
    }
    
    func menuDidClose(_ menu: NSMenu) {
        if menu == deviceMenu {
            deviceRefreshTimer?.invalidate()
            deviceRefreshTimer = nil
            ble.stopScanning()
        }
    }
    
    func updateRSSI() {
        let confirmed = ble.hasValidSignal
        if !confirmed { interaction.reset() }
        if confirmed && !previouslyConfirmed && ble.presence && isScreenLocked() {
            checkInteraction(locked: true)
            if !displaySleep { tryUnlockScreen(trigger: "signal-restored") }
        }
        previouslyConfirmed = confirmed
        let readings = ble.ids.compactMap { ble.reading($0)?.rssi }
        lastRSSI = ble.group.rule == .all ? readings.min() : readings.max()
        if ble.ids.count > 1 {
            let count = ble.ids.filter(ble.isNear).count
            let rule = ble.group.rule == .all ? t("group_all") : t("group_any")
            monitorMenuItem?.title = "\(rule) · \(count)/\(ble.ids.count)"
        } else if let id = ble.ids.first, let rssi = lastRSSI {
            monitorMenuItem?.title = "\(rssi) dBm · " + t(ble.isActive(id) ? "panel_active" : "panel_passive")
        } else {
            monitorMenuItem?.title = ble.ids.isEmpty ? t("device_not_set") : t("not_detected")
        }
        let live = !readings.isEmpty
        if live != connected {
            connected = live
            statusItem.button?.image = NSImage(named: live ? "StatusBarConnected" : "StatusBarDisconnected")
        }
    }

    func bluetoothPowerWarn() {
        errorModal(t("bluetooth_power_warn"))
    }

    func notifyUser(_ reason: String) {
        let un = NSUserNotification()
        un.title = "BLEUnlock"
        un.informativeText = t(reason == "lost" ? "event_lost" : "event_away")
        un.deliveryDate = Date().addingTimeInterval(1)
        NSUserNotificationCenter.default.scheduleNotification(un)
        userNotification = un
    }

    func userNotificationCenter(_ center: NSUserNotificationCenter,
                                shouldPresent notification: NSUserNotification) -> Bool {
        return true
    }

    func userNotificationCenter(_ center: NSUserNotificationCenter,
                                didActivate notification: NSUserNotification) {
        if notification != userNotification {
            NSWorkspace.shared.open(URL(string: "https://github.com/ryekee/BLEUnlock/releases")!)
            NSUserNotificationCenter.default.removeDeliveredNotification(notification)
        }
    }

    private var eventScript: URL? {
        let directory = try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: false)
        return directory?.appendingPathComponent("event")
    }

    @discardableResult
    func runScript(_ arg: String, rssi: Int?) -> Bool {
        guard let file = eventScript, FileManager.default.isExecutableFile(atPath: file.path) else { return false }
        let process = Process()
        process.executableURL = file
        process.arguments = [arg] + (rssi.map { [String($0)] } ?? [])
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    func pauseNowPlaying() {
        guard prefs.bool(forKey: "pauseItunes") else { return }
        playback.pauseIfPlaying()
    }

    func playNowPlaying() {
        guard prefs.bool(forKey: "pauseItunes") else { return }
        playback.resumeIfPausedByUs()
    }

    func lockOrSaveScreen() {
        events.requestedLock(at: uptime)
        events.record("event_lock_request")
        let success: Bool
        if prefs.bool(forKey: "screensaver") {
            success = NSWorkspace.shared.launchApplication("ScreenSaverEngine")
        } else {
            success = SACLockScreenImmediate() == 0
            if success && prefs.bool(forKey: "sleepDisplay") { sleepDisplay() }
        }
        if !success { events.record("event_failed") }
    }

    func updatePresence(_ change: ProximityGroup.Change) {
        let reason = change.reason
        let detail = deviceDetail(change.id, lastRSSI: change.lastRSSI)
        logUnlock("Presence edge: present=\(change.present) reason=\(reason)")
        if change.present {
            events.record("event_near", detail: detail)
            if let un = userNotification {
                NSUserNotificationCenter.default.removeScheduledNotification(un)
                NSUserNotificationCenter.default.removeDeliveredNotification(un)
                userNotification = nil
            }
            if ScreenLockState.current() == false { playNowPlaying() }
            if wakePolicy.arrive(enabled: prefs.bool(forKey: "wakeOnProximity"),
                                 displayAsleep: displaySleep, systemAsleep: systemSleep,
                                 manuallyLocked: manualLock, lid: LidState.read()) {
                logUnlock("Presence requested display wake")
                events.record("event_wake")
                wakeDisplay()
            }
            tryUnlockScreen(trigger: "presence-close")
        } else {
            events.record(reason == "lost" ? "event_lost" : "event_away", detail: detail)
            wakePolicy.depart()
            cancelUnlockAttempt(reason: "presence-\(reason)")
            let actions = DepartureActions(prefs: prefs, locked: ScreenLockState.current())
            if actions.pause { pauseNowPlaying() }
            if actions.lock { lockOrSaveScreen() }
            if actions.notify { notifyUser(reason) }
            if actions.script {
                let launched = runScript(reason, rssi: change.lastRSSI)
                events.record(launched ? "event_script" : "event_script_failed")
            }
        }
    }

    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var needsInteraction: Bool { prefs.bool(forKey: "requireUserInput") }
    private var inputAllowed: Bool { !needsInteraction || interaction.allows(at: uptime) }

    private func checkInteraction(locked: Bool?) {
        guard needsInteraction, locked == true, ble.hasValidSignal, ble.presence, !manualLock,
              !systemSleep, !prefs.bool(forKey: "wakeWithoutUnlocking"), LidState.read() == .open else {
            interaction.reset()
            return
        }
        guard unlockTimer == nil, unlockSubmissionAt == nil, !unlockAttemptInProgress else { return }
        let waiting = interaction.isWaiting
        let authorized = interaction.observe(.read(), at: uptime, displayAwake: !displaySleep,
                                             inputAge: InputCounts.inputAge())
        if !waiting && interaction.isWaiting { events.record("event_waiting") }
        if authorized { tryUnlockScreen(trigger: "user-input") }
    }

    func logUnlock(_ message: String) {
        guard prefs.bool(forKey: "unlockDiagnostics") else { return }
        os_log("%{public}@", log: unlockLogger, type: .default, message)
    }

    private func lockStateDescription(_ state: Bool?) -> String {
        guard let state = state else { return "unknown" }
        return state ? "locked" : "unlocked"
    }

    private func unlockEligibilityReasons() -> [String] {
        var reasons: [String] = []
        if LidState.read() != .open { reasons.append("lid-not-open") }
        if manualLock { reasons.append("manual-lock") }
        if !ble.hasValidSignal { reasons.append("signal-unconfirmed") }
        if !ble.presence { reasons.append("presence-absent") }
        if !inputAllowed { reasons.append("waiting-for-user-input") }
        if systemSleep { reasons.append("system-asleep") }
        if displaySleep { reasons.append("display-asleep") }
        if prefs.bool(forKey: "wakeWithoutUnlocking") { reasons.append("wake-only") }
        return reasons
    }

    private func logUnlockSnapshot(reason: String) {
        guard prefs.bool(forKey: "unlockDiagnostics") else { return }
        lastDiagnosticSnapshotAt = Date().timeIntervalSince1970
        let trusted = AXIsProcessTrusted()
        let postAccess: Bool
        if #available(macOS 10.15, *) {
            postAccess = CGPreflightPostEventAccess()
        } else {
            postAccess = trusted
        }
        let rssi = lastRSSI.map { String($0) } ?? "unknown"
        let bluetoothState = ble.centralMgr?.state.rawValue ?? -1
        logUnlock("Snapshot reason=\(reason) configured=\(!ble.ids.isEmpty) " +
            "btState=\(bluetoothState) presence=\(ble.presence) rssi=\(rssi) " +
            "deviceCount=\(ble.ids.count) rule=\(ble.group.rule.rawValue) " +
            "screen=\(lockStateDescription(ScreenLockState.current())) manualLock=\(manualLock) " +
            "systemSleep=\(systemSleep) displaySleep=\(displaySleep) " +
            "wakeOnly=\(prefs.bool(forKey: "wakeWithoutUnlocking")) " +
            "timerPending=\(unlockTimer != nil) submissionPending=\(unlockSubmissionAt != nil) " +
            "attemptInProgress=\(unlockAttemptInProgress) axTrusted=\(trusted) " +
            "postEvents=\(postAccess) inputTargetReady=\(systemUnlockTarget() != nil)")
    }

    func isScreenLocked() -> Bool {
        return ScreenLockState.current() == true
    }

    func cancelUnlockAttempt(reason: String = "unspecified") {
        if unlockTimer != nil || unlockSubmissionAt != nil || unlockAttemptInProgress {
            logUnlock("Cancel attempt: reason=\(reason) timerPending=\(unlockTimer != nil) " +
                "submissionPending=\(unlockSubmissionAt != nil) inProgress=\(unlockAttemptInProgress)")
        }
        interaction.reset()
        unlockGeneration &+= 1
        unlockTimer?.invalidate()
        unlockTimer = nil
        unlockSubmissionAt = nil
    }

    func unlockIsEligible() -> Bool {
        return LidState.read() == .open && !manualLock && ble.presence && ble.hasValidSignal && inputAllowed &&
            !systemSleep && !displaySleep && !prefs.bool(forKey: "wakeWithoutUnlocking")
    }

    func systemUnlockTarget() -> SystemUnlockTarget? {
        return SystemUnlockTarget.frontmost(allowPlatformSSO: prefs.bool(forKey: "allowPlatformSSOUnlock"))
    }

    func canSendUnlock(to target: SystemUnlockTarget) -> Bool {
        return unlockIsEligible() && isScreenLocked() &&
            (!target.isPlatformSSO || prefs.bool(forKey: "allowPlatformSSOUnlock")) && target.isCurrent()
    }

    func canPostKeyboardEvents() -> Bool {
        if #available(macOS 10.15, *) { return CGPreflightPostEventAccess() }
        return AXIsProcessTrusted()
    }

    func sendPassword(_ password: String, to target: SystemUnlockTarget) -> Bool {
        do {
            logUnlock("Constructing input events")
            let events = try UnlockKeyboard.events(for: password)
            logUnlock("Input events constructed; starting directed delivery")
            let generation = unlockGeneration
            let delivered = UnlockKeyboard.deliver(events, canContinue: {
                generation == self.unlockGeneration && self.canSendUnlock(to: target)
            }, willSubmit: {
                self.lastScreenLocked = true
                self.unlockSubmissionAt = Date().timeIntervalSince1970
            }, post: { event in
                // Never route credentials through the system-wide foreground event stream.
                event.postToPid(target.processIdentifier)
            })
            if !delivered { logUnlock("Cancelled: lock, proximity, or login window changed") }
            return delivered
        } catch UnlockKeyboard.InputError.emptyPassword {
            logUnlock("Cancelled: stored credential is empty")
            return false
        } catch {
            logUnlock("Cancelled: could not construct keyboard events")
            return false
        }
    }

    func refreshScreenLockState() {
        let observedState = ScreenLockState.current()
        let description = lockStateDescription(observedState)
        if description != lastDiagnosticScreenState {
            logUnlock("Screen state changed: \(lastDiagnosticScreenState ?? "initial") -> \(description)")
            lastDiagnosticScreenState = description
        }
        if prefs.bool(forKey: "unlockDiagnostics"),
           Date().timeIntervalSince1970 - lastDiagnosticSnapshotAt >= 15 {
            logUnlockSnapshot(reason: "periodic")
        }
        guard let locked = observedState else {
            interaction.reset()
            return
        }
        let wasLocked = lastScreenLocked
        if locked && wasLocked != true { onLockObserved() }
        lastScreenLocked = locked
        checkInteraction(locked: locked)
        if !locked && (wasLocked == true || unlockSubmissionAt != nil) { onUnlock() }
        if let submittedAt = unlockSubmissionAt,
           Date().timeIntervalSince1970 - submittedAt > 10 {
            logUnlock("No unlock confirmation received; password will not be retried automatically")
            unlockSubmissionAt = nil
        }
    }

    func tryUnlockScreen(trigger: String = "unspecified", readinessDeadline: TimeInterval? = nil) {
        var blockers = unlockEligibilityReasons()
        if unlockTimer != nil { blockers.append("timer-pending") }
        if unlockSubmissionAt != nil { blockers.append("submission-pending") }
        if unlockAttemptInProgress { blockers.append("attempt-in-progress") }
        logUnlock("Attempt requested: trigger=\(trigger) blockers=\(blockers.isEmpty ? "none" : blockers.joined(separator: ","))")
        guard blockers.isEmpty else { return }

        if readinessDeadline == nil, inScreensaver, isScreenLocked(), canPostKeyboardEvents(),
           let target = systemUnlockTarget() {
            // In screensaver, make sure Login panel is displayed
            let src = CGEventSource(stateID: .hidSystemState)
            // Esc key down and up
            CGEvent(keyboardEventSource: src, virtualKey: 0x35, keyDown: true)?.postToPid(target.processIdentifier)
            CGEvent(keyboardEventSource: src, virtualKey: 0x35, keyDown: false)?.postToPid(target.processIdentifier)
        }

        let readyBy = readinessDeadline ?? Date().timeIntervalSince1970 + 5
        let generation = unlockGeneration
        logUnlock("Attempt timer scheduled: trigger=\(trigger) generation=\(generation)")
        unlockTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false, block: { [weak self] _ in
            guard let self = self else { return }
            self.unlockTimer = nil
            self.logUnlock("Attempt timer fired: trigger=\(trigger) generation=\(generation)")
            guard !self.unlockAttemptInProgress else {
                self.logUnlock("Cancelled before fetch: attempt-in-progress")
                return
            }
            self.unlockAttemptInProgress = true
            defer {
                self.unlockAttemptInProgress = false
                if self.unlockTimer == nil { self.interaction.finish() }
            }
            guard generation == self.unlockGeneration else {
                self.logUnlock("Cancelled before fetch: generation-changed")
                return
            }
            let eligibilityReasons = self.unlockEligibilityReasons()
            guard eligibilityReasons.isEmpty else {
                self.logUnlock("Cancelled before fetch: \(eligibilityReasons.joined(separator: ","))")
                return
            }
            let state = ScreenLockState.current()
            guard state == true else {
                self.logUnlock("Skipped: console is not confirmed locked; screen=\(self.lockStateDescription(state))")
                return
            }
            guard self.canPostKeyboardEvents() else {
                self.logUnlock("Skipped: keyboard event permission is missing")
                return
            }
            guard let target = self.systemUnlockTarget() else {
                self.logUnlock("Input target not ready: \(SystemUnlockTarget.diagnostic())")
                if generation == self.unlockGeneration, self.unlockIsEligible(),
                   self.isScreenLocked(), Date().timeIntervalSince1970 < readyBy {
                    // Only wait for a ready UI before reading or submitting any credential.
                    self.unlockAttemptInProgress = false
                    self.tryUnlockScreen(trigger: trigger, readinessDeadline: readyBy)
                } else {
                    self.logUnlock("Skipped: no verified input target became ready within five seconds")
                }
                return
            }
            self.logUnlock("Automatic Keychain fetch starting: allowUI=false")
            guard let password = self.fetchPassword(warn: false, allowUI: false) else {
                self.logUnlock("Cancelled after fetch: no usable stored credential")
                return
            }
            self.logUnlock("Automatic Keychain fetch returned a credential")
            guard generation == self.unlockGeneration else {
                self.logUnlock("Cancelled after fetch: generation-changed")
                return
            }
            let remainingReasons = self.unlockEligibilityReasons()
            guard remainingReasons.isEmpty else {
                self.logUnlock("Cancelled after fetch: \(remainingReasons.joined(separator: ","))")
                return
            }
            guard self.canSendUnlock(to: target) else {
                self.logUnlock("Cancelled after fetch: confirmed lock or verified active login window changed")
                return
            }
            if self.sendPassword(password, to: target) {
                self.events.record("event_unlock_request")
                self.logUnlock("Password submitted to verified system UI; awaiting confirmation")
            }
        })
    }

    @objc func onDisplayWake() {
        logUnlock("Display wake observed")
        displaySleep = false
        wakePolicy.reset()
        checkInteraction(locked: ScreenLockState.current())
        tryUnlockScreen(trigger: "display-wake")
    }

    @objc func onDisplaySleep() {
        logUnlock("Display sleep observed")
        displaySleep = true
        cancelUnlockAttempt(reason: "display-sleep")
        checkInteraction(locked: ScreenLockState.current())
    }

    @objc func onSystemWake() {
        logUnlock("System wake observed")
        systemWakeTimer?.invalidate()
        systemWakeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false, block: { [weak self] _ in
            guard let self = self else { return }
            self.logUnlock("System wake delay completed")
            NSApp.setActivationPolicy(.accessory) // Hide Dock icon again
            self.systemSleep = false
            self.ble.setMonitoringPaused((self.pausedUntil ?? .distantPast) > Date())
            self.tryUnlockScreen(trigger: "system-wake")
        })
    }
    
    @objc func onSystemSleep() {
        logUnlock("System sleep observed")
        systemWakeTimer?.invalidate()
        wakePolicy.reset()
        systemSleep = true
        ble.setMonitoringPaused(true)
        cancelUnlockAttempt(reason: "system-sleep")
        // Set activation policy to regular, so the CBCentralManager can scan for peripherals
        // when the Bluetooth will become on again.
        // This enables Dock icon but the screen is off anyway.
        NSApp.setActivationPolicy(.regular)
    }

    @objc func onLockObserved() {
        guard lastScreenLocked != true else { return }
        lastScreenLocked = true
        let requested = events.observeLock(at: uptime)
        var context = requested ? [] : [t("event_no_request")]
        context += deviceRows().compactMap { row in row.rssi.map { "\(row.name) \($0) dBm" } }
        events.record("event_locked", detail: context.isEmpty ? nil : context.joined(separator: " · "))
        // A lock while the owner is still nearby must survive display wake and signal loss.
        guard ble.presence && !systemSleep else { return }
        manualLock = true
        wakePolicy.reset()
        cancelUnlockAttempt(reason: "manual-lock")
    }

    @objc func onUnlock() {
        let state = ScreenLockState.current()
        guard state == false else {
            logUnlock("Unlock handler skipped: screen=\(lockStateDescription(state))")
            return
        }
        let now = Date().timeIntervalSince1970
        guard now - lastUnlockHandledAt > 1 else { return }
        events.record("event_unlocked")
        lastUnlockHandledAt = now
        lastScreenLocked = false
        let submitted = unlockSubmissionAt.map { now - $0 <= 10 } ?? false
        cancelUnlockAttempt(reason: "unlock-observed")
        playNowPlaying()
        if submitted {
            unlockedAt = now
            logUnlock("Unlock confirmed")
            runScript("unlocked", rssi: lastRSSI)
        } else {
            logUnlock("Unlock observed without a pending submission")
        }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: false, block: { _ in
            print("onUnlock")
            if Date().timeIntervalSince1970 >= self.unlockedAt + 10 && ScreenLockState.current() == false {
                if !self.prefs.bool(forKey: "wakeWithoutUnlocking") {
                    self.runScript("intruded", rssi: self.lastRSSI)
                }
            }
        })
        manualLock = false
    }

    @objc func onScreensaverStart() {
        events.record("event_saver")
        inScreensaver = true
    }

    @objc func onScreensaverStop() {
        print("screensaver stop")
        inScreensaver = false
    }

    func errorModal(_ msg: String, info: String? = nil) {
        let alert = NSAlert()
        alert.messageText = msg
        alert.informativeText = info ?? ""
        alert.window.title = "BLEUnlock"
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    
    func storePassword(_ password: String) {
        let pw = password.data(using: .utf8)!
        
        let query: [String: Any] = [
            String(kSecClass): kSecClassGenericPassword,
            String(kSecAttrAccount): NSUserName(),
            String(kSecAttrService): Bundle.main.bundleIdentifier ?? "BLEUnlock",
            String(kSecAttrLabel): "BLEUnlock",
            String(kSecValueData): pw,
        ]
        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            let err = SecCopyErrorMessageString(status, nil)
            errorModal("Failed to store password to Keychain", info: err as String? ?? "Status \(status)")
            return
        }
    }

    func fetchPassword(warn: Bool = false, allowUI: Bool = true) -> String? {
        var query: [String: Any] = [
            String(kSecClass): kSecClassGenericPassword,
            String(kSecAttrAccount): NSUserName(),
            String(kSecAttrService): Bundle.main.bundleIdentifier ?? "BLEUnlock",
            String(kSecReturnData): kCFBooleanTrue!,
            String(kSecMatchLimit): kSecMatchLimitOne,
        ]
        if !allowUI {
            query[String(kSecUseAuthenticationUI)] = kSecUseAuthenticationUIFail
        }
        
        var item: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        logUnlock("Keychain fetch completed: status=\(status) allowUI=\(allowUI)")
        if (status == errSecItemNotFound) {
            if allowUI && warn {
                errorModal(t("password_not_set"))
            }
            return nil
        }
        guard status == errSecSuccess else {
            if allowUI {
                let info = SecCopyErrorMessageString(status, nil)
                errorModal("Failed to retrieve password", info: info as String? ?? "Status \(status)")
            }
            return nil
        }
        guard let data = item as? Data else {
            logUnlock("Keychain fetch cancelled: unexpected result type")
            if allowUI { errorModal("Failed to convert password") }
            return nil
        }
        guard let password = String(data: data, encoding: .utf8) else {
            logUnlock("Keychain fetch cancelled: invalid UTF-8 data")
            if allowUI { errorModal("Failed to convert password") }
            return nil
        }
        return password
    }
    
    @objc func askPassword() {
        let msg = NSAlert()
        msg.addButton(withTitle: t("ok"))
        msg.addButton(withTitle: t("cancel"))
        msg.messageText = t("enter_password")
        msg.informativeText = t("password_info")
        msg.window.title = "BLEUnlock"

        let txt = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 20))
        msg.accessoryView = txt
        txt.becomeFirstResponder()
        NSApp.activate(ignoringOtherApps: true)
        let response = msg.runModal()
        
        if (response == .alertFirstButtonReturn) {
            let pw = txt.stringValue
            storePassword(pw)
        }
    }
    
    @objc func setRSSIThreshold() {
        let msg = NSAlert()
        msg.addButton(withTitle: t("ok"))
        msg.addButton(withTitle: t("cancel"))
        msg.messageText = t("enter_rssi_threshold")
        msg.informativeText = t("enter_rssi_threshold_info")
        msg.window.title = "BLEUnlock"
        
        let txt = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 20))
        txt.placeholderString = String(ble.thresholdRSSI)
        msg.accessoryView = txt
        txt.becomeFirstResponder()
        NSApp.activate(ignoringOtherApps: true)
        let response = msg.runModal()
        
        if (response == .alertFirstButtonReturn) {
            let val = txt.intValue
            ble.thresholdRSSI = Int(val)
            prefs.set(val, forKey: "thresholdRSSI")
        }
    }

    @objc func toggleWakeOnProximity(_ menuItem: NSMenuItem) {
        let value = !prefs.bool(forKey: "wakeOnProximity")
        menuItem.state = value ? .on : .off
        wakePolicy.reset()
        prefs.set(value, forKey: "wakeOnProximity")
    }

    private func flip(_ key: String, _ item: NSMenuItem) {
        let enabled = !prefs.bool(forKey: key)
        prefs.set(enabled, forKey: key)
        item.state = enabled ? .on : .off
    }

    @objc func toggleAutoLock(_ item: NSMenuItem) { flip("autoLock", item) }
    @objc func toggleNotification(_ item: NSMenuItem) { flip("notifyDeparture", item) }
    @objc func toggleDepartureScript(_ item: NSMenuItem) { flip("runDepartureScript", item) }
    @objc func toggleRequireInput(_ item: NSMenuItem) {
        flip("requireUserInput", item)
        cancelUnlockAttempt(reason: "interaction-mode-change")
    }

    @objc func setTimeout(_ menuItem: NSMenuItem) {
        let value = menuItem.tag
        prefs.set(value, forKey: "timeout")
        ble.signalTimeout = Double(value)
        ble.resetSignalTimer()
    }

    @objc func setLockDelay(_ menuItem: NSMenuItem) {
        let value = menuItem.tag
        prefs.set(value, forKey: "lockDelay")
        ble.proximityTimeout = Double(value)
    }

    func refreshLaunchAtLogin() {
        let item = mainMenu.items.first { $0.action == #selector(toggleLaunchAtLogin) }
        item?.state = LaunchAtLogin.enabled ? .on : .off
    }

    @objc func toggleLaunchAtLogin(_ menuItem: NSMenuItem) {
        defer { refreshLaunchAtLogin() }
        do {
            try LaunchAtLogin.setEnabled(menuItem.state != .on)
        } catch {
            menuPopover.close()
            if #available(macOS 13.0, *), SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else {
                errorModal(t("launch_at_login"), info: error.localizedDescription)
            }
        }
    }

    @objc func togglePauseNowPlaying(_ menuItem: NSMenuItem) {
        let pauseNowPlaying = !prefs.bool(forKey: "pauseItunes")
        prefs.set(pauseNowPlaying, forKey: "pauseItunes")
        if !pauseNowPlaying { playback.cancel() }
        menuItem.state = pauseNowPlaying ? .on : .off
    }
    
    @objc func toggleUseScreensaver(_ menuItem: NSMenuItem) {
        let value = !prefs.bool(forKey: "screensaver")
        prefs.set(value, forKey: "screensaver")
        menuItem.state = value ? .on : .off
    }

    @objc func toggleSleepDisplay(_ menuItem: NSMenuItem) {
        let value = !prefs.bool(forKey: "sleepDisplay")
        prefs.set(value, forKey: "sleepDisplay")
        menuItem.state = value ? .on : .off
    }
    
    @objc func togglePassiveMode(_ menuItem: NSMenuItem) {
        let passiveMode = !prefs.bool(forKey: "passiveMode")
        prefs.set(passiveMode, forKey: "passiveMode")
        menuItem.state = passiveMode ? .on : .off
        cancelUnlockAttempt(reason: "passive-mode-change")
        ble.setPassiveMode(passiveMode)
    }

    @objc func toggleWakeWithoutUnlocking(_ menuItem: NSMenuItem) {
        let wakeWithoutUnlocking = !prefs.bool(forKey: "wakeWithoutUnlocking")
        prefs.set(wakeWithoutUnlocking, forKey: "wakeWithoutUnlocking")
        cancelUnlockAttempt(reason: "unlock-mode-change")
        menuItem.state = wakeWithoutUnlocking ? .on : .off
    }

    @objc func togglePlatformSSOUnlock(_ menuItem: NSMenuItem) {
        let enabled = !prefs.bool(forKey: "allowPlatformSSOUnlock")
        prefs.set(enabled, forKey: "allowPlatformSSOUnlock")
        menuItem.state = enabled ? .on : .off
        cancelUnlockAttempt(reason: "platform-sso-setting-changed")
    }

    @objc func lockNow() {
        guard !isScreenLocked() else { return }
        manualLock = true
        wakePolicy.reset()
        events.record("event_manual")
        cancelUnlockAttempt(reason: "lock-now")
        pauseNowPlaying()
        lockOrSaveScreen()
    }
    
    @objc func toggleDiagnostics(_ sender: NSMenuItem) {
        let enabled = !prefs.bool(forKey: "unlockDiagnostics")
        prefs.set(enabled, forKey: "unlockDiagnostics")
        sender.state = enabled ? .on : .off
    }

    @objc func showAboutBox() {
        AboutBox.showAboutBox()
    }

    func constructRSSIMenu(_ menu: NSMenu, _ action: Selector) {
        menu.addItem(withTitle: t("closer"), action: nil, keyEquivalent: "")
        for proximity in Thresholds.choices.reversed() {
            let item = menu.addItem(withTitle: "\(proximity) dBm", action: action, keyEquivalent: "")
            item.tag = proximity
        }
        menu.addItem(withTitle: t("farther"), action: nil, keyEquivalent: "")
        menu.delegate = self
    }
    
    func constructMenu() {
        monitorMenuItem = mainMenu.addItem(withTitle: t("device_not_set"), action: nil, keyEquivalent: "")
        
        var item: NSMenuItem

        item = mainMenu.addItem(withTitle: t("lock_now"), action: #selector(lockNow), keyEquivalent: "")
        mainMenu.addItem(NSMenuItem.separator())

        item = mainMenu.addItem(withTitle: t("device"), action: nil, keyEquivalent: "")
        item.submenu = deviceMenu
        deviceMenu.delegate = self
        deviceMenu.addItem(withTitle: t("scanning"), action: nil, keyEquivalent: "")

        mainMenu.addItem(withTitle: t("remove_device"), action: #selector(removeFocusedDevice), keyEquivalent: "")
        for rule in [GroupRule.all, .any] {
            let title = t(rule == .all ? "group_all" : "group_any")
            let entry = mainMenu.addItem(withTitle: title, action: #selector(setGroupRule), keyEquivalent: "")
            entry.representedObject = rule.rawValue
        }
        mainMenu.addItem(withTitle: t("departure_threshold"), action: nil, keyEquivalent: "").submenu = lockRSSIMenu
        constructRSSIMenu(lockRSSIMenu, #selector(setLockRSSI))
        mainMenu.addItem(withTitle: t("arrival_threshold"), action: nil, keyEquivalent: "").submenu = unlockRSSIMenu
        constructRSSIMenu(unlockRSSIMenu, #selector(setUnlockRSSI))
        mainMenu.addItem(withTitle: t("reset_thresholds"), action: #selector(resetThresholds), keyEquivalent: "")
        for (title, key, action) in [
            ("panel_lock", "autoLock", #selector(toggleAutoLock)),
            ("notify_departure", "notifyDeparture", #selector(toggleNotification)),
            ("run_departure_script", "runDepartureScript", #selector(toggleDepartureScript)),
            ("require_user_input", "requireUserInput", #selector(toggleRequireInput))
        ] {
            let entry = mainMenu.addItem(withTitle: t(title), action: action, keyEquivalent: "")
            entry.state = prefs.bool(forKey: key) ? .on : .off
        }

        let lockDelayItem = mainMenu.addItem(withTitle: t("lock_delay"), action: nil, keyEquivalent: "")
        lockDelayItem.submenu = lockDelayMenu
        lockDelayMenu.addItem(withTitle: "2 " + t("seconds"), action: #selector(setLockDelay), keyEquivalent: "").tag = 2
        lockDelayMenu.addItem(withTitle: "5 " + t("seconds"), action: #selector(setLockDelay), keyEquivalent: "").tag = 5
        lockDelayMenu.addItem(withTitle: "15 " + t("seconds"), action: #selector(setLockDelay), keyEquivalent: "").tag = 15
        lockDelayMenu.addItem(withTitle: "30 " + t("seconds"), action: #selector(setLockDelay), keyEquivalent: "").tag = 30
        lockDelayMenu.addItem(withTitle: "1 " + t("minute"), action: #selector(setLockDelay), keyEquivalent: "").tag = 60
        lockDelayMenu.addItem(withTitle: "2 " + t("minutes"), action: #selector(setLockDelay), keyEquivalent: "").tag = 120
        lockDelayMenu.addItem(withTitle: "5 " + t("minutes"), action: #selector(setLockDelay), keyEquivalent: "").tag = 300
        lockDelayMenu.delegate = self

        let timeoutItem = mainMenu.addItem(withTitle: t("timeout"), action: nil, keyEquivalent: "")
        timeoutItem.submenu = timeoutMenu
        timeoutMenu.addItem(withTitle: "30 " + t("seconds"), action: #selector(setTimeout), keyEquivalent: "").tag = 30
        timeoutMenu.addItem(withTitle: "1 " + t("minute"), action: #selector(setTimeout), keyEquivalent: "").tag = 60
        timeoutMenu.addItem(withTitle: "2 " + t("minutes"), action: #selector(setTimeout), keyEquivalent: "").tag = 120
        timeoutMenu.addItem(withTitle: "5 " + t("minutes"), action: #selector(setTimeout), keyEquivalent: "").tag = 300
        timeoutMenu.addItem(withTitle: "10 " + t("minutes"), action: #selector(setTimeout), keyEquivalent: "").tag = 600
        timeoutMenu.delegate = self

        item = mainMenu.addItem(withTitle: t("wake_on_proximity"), action: #selector(toggleWakeOnProximity), keyEquivalent: "")
        if prefs.bool(forKey: "wakeOnProximity") {
            item.state = .on
        }

        item = mainMenu.addItem(withTitle: t("wake_without_unlocking"), action: #selector(toggleWakeWithoutUnlocking), keyEquivalent: "")
        if prefs.bool(forKey: "wakeWithoutUnlocking") {
            item.state = .on
        }

        item = mainMenu.addItem(withTitle: NSLocalizedString("allow_platform_sso_unlock",
            value: "Use Platform SSO Lock Screen", comment: "Opt in to native Platform SSO Mac unlock"),
            action: #selector(togglePlatformSSOUnlock), keyEquivalent: "")
        item.state = prefs.bool(forKey: "allowPlatformSSOUnlock") ? .on : .off
        item.toolTip = NSLocalizedString("platform_sso_unlock_help",
            value: "Enable only for the native Mac lock screen that accepts your Mac login password.",
            comment: "Scope of the native Platform SSO unlock option")

        item = mainMenu.addItem(withTitle: t("pause_now_playing"), action: #selector(togglePauseNowPlaying), keyEquivalent: "")
        if prefs.bool(forKey: "pauseItunes") {
            item.state = .on
        }

        item = mainMenu.addItem(withTitle: t("use_screensaver_to_lock"), action: #selector(toggleUseScreensaver), keyEquivalent: "")
        if prefs.bool(forKey: "screensaver") {
            item.state = .on
        }

        item = mainMenu.addItem(withTitle: t("sleep_display"), action: #selector(toggleSleepDisplay), keyEquivalent: "")
        if prefs.bool(forKey: "sleepDisplay") {
            item.state = .on
        }
        
        mainMenu.addItem(withTitle: t("unlock_permissions"), action: #selector(showUnlockPermissions), keyEquivalent: "")
        mainMenu.addItem(withTitle: t("set_password"), action: #selector(askPassword), keyEquivalent: "")

        item = mainMenu.addItem(withTitle: t("passive_mode"), action: #selector(togglePassiveMode), keyEquivalent: "")
        item.state = prefs.bool(forKey: "passiveMode") ? .on : .off
        
        item = mainMenu.addItem(withTitle: t("launch_at_login"), action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        item.state = LaunchAtLogin.enabled ? .on : .off
        
        mainMenu.addItem(withTitle: t("set_rssi_threshold"), action: #selector(setRSSIThreshold),
                         keyEquivalent: "")

        mainMenu.addItem(NSMenuItem.separator())
        let diagnostics = mainMenu.addItem(withTitle: t("diagnostics"), action: #selector(toggleDiagnostics), keyEquivalent: "")
        diagnostics.state = prefs.bool(forKey: "unlockDiagnostics") ? .on : .off
        mainMenu.addItem(withTitle: t("about"), action: #selector(showAboutBox), keyEquivalent: "")
        mainMenu.addItem(NSMenuItem.separator())
        mainMenu.addItem(withTitle: t("quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        for menu in [mainMenu, lockRSSIMenu, unlockRSSIMenu, timeoutMenu, lockDelayMenu] {
            for entry in menu.items where entry.action != nil && !entry.hasSubmenu {
                entry.target = entry.action == #selector(NSApplication.terminate(_:)) ? NSApp : self
            }
        }
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            menuPopover.delegate = self
            menuPopover.behavior = .transient
            menuPopover.animates = false
        }
    }

    private var hasUnlockPermissions: Bool {
        canPostKeyboardEvents() &&
            (!prefs.bool(forKey: "allowPlatformSSOUnlock") || AXIsProcessTrusted())
    }

    @objc func showUnlockPermissions() {
        let canUnlock = hasUnlockPermissions
        let alert = NSAlert()
        alert.messageText = t(canUnlock ? "unlock_permissions_ready" : "unlock_permissions_needed")
        alert.informativeText = t(canUnlock ? "unlock_permissions_ready_detail" : "unlock_permissions_steps")
        if !canUnlock {
            alert.addButton(withTitle: t("unlock_permissions_settings"))
        }
        alert.addButton(withTitle: t(canUnlock ? "unlock_permissions_ok" : "unlock_permissions_later"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn && !canUnlock,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        let migrating = prefs.object(forKey: "monitoredDevices") == nil
        monitorSettings.prepare()
        if migrating, prefs.bool(forKey: "autoLock"), let script = eventScript,
           FileManager.default.isExecutableFile(atPath: script.path) {
            prefs.set(true, forKey: "runDepartureScript")
        }
        LaunchAtLogin.migrateIfNeeded()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        logUnlock("Startup version=\(version) build=\(build)")
        if let button = statusItem.button {
            button.image = NSImage(named: "StatusBarDisconnected")
            constructMenu()
        }
        ble.delegate = self
        let timeout = prefs.integer(forKey: "timeout")
        if timeout != 0 {
            ble.signalTimeout = Double(timeout)
        }
        ble.setPassiveMode(prefs.bool(forKey: "passiveMode"))
        let thresholdRSSI = prefs.integer(forKey: "thresholdRSSI")
        if thresholdRSSI != 0 {
            ble.thresholdRSSI = thresholdRSSI
        }
        let lockDelay = prefs.integer(forKey: "lockDelay")
        if lockDelay != 0 {
            ble.proximityTimeout = Double(lockDelay)
        }

        applyMonitoring()
        NSUserNotificationCenter.default.delegate = self

        let nc = NSWorkspace.shared.notificationCenter;
        nc.addObserver(self, selector: #selector(onDisplaySleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(onDisplayWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        nc.addObserver(self, selector: #selector(onSystemSleep), name: NSWorkspace.willSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(onSystemWake), name: NSWorkspace.didWakeNotification, object: nil)

        let dnc = DistributedNotificationCenter.default
        dnc.addObserver(self, selector: #selector(onLockObserved), name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        dnc.addObserver(self, selector: #selector(onUnlock), name: NSNotification.Name(rawValue: "com.apple.screenIsUnlocked"), object: nil)
        dnc.addObserver(self, selector: #selector(onUnlock), name: NSNotification.Name(rawValue: "com.apple.sessionagent.screenIsUnlocked"), object: nil)
        dnc.addObserver(self, selector: #selector(onScreensaverStart), name: NSNotification.Name(rawValue: "com.apple.screensaver.didstart"), object: nil)
        dnc.addObserver(self, selector: #selector(onScreensaverStop), name: NSNotification.Name(rawValue: "com.apple.screensaver.didstop"), object: nil)

        lastScreenLocked = ScreenLockState.current()
        manualLock = lastScreenLocked == true
        lastDiagnosticScreenState = lockStateDescription(lastScreenLocked)
        screenStateTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true, block: { [weak self] _ in
            self?.refreshScreenLockState()
        })
        if let timer = screenStateTimer {
            timer.tolerance = 0.25
            RunLoop.main.add(timer, forMode: .common)
        }

        if !ble.ids.isEmpty && !prefs.bool(forKey: "wakeWithoutUnlocking") && fetchPassword() == nil {
            askPassword()
        }
        if !ble.ids.isEmpty, !prefs.bool(forKey: "wakeWithoutUnlocking"),
           !hasUnlockPermissions {
            DispatchQueue.main.async { self.showUnlockPermissions() }
        }

        // Hide dock icon.
        // This is required because we can't have LSUIElement set to true in Info.plist,
        // otherwise CBCentralManager.scanForPeripherals won't work.
        NSApp.setActivationPolicy(.accessory)
        logUnlockSnapshot(reason: "startup-ready")
    }
    
    func applicationWillTerminate(_ aNotification: Notification) {
        logUnlock("Application terminating")
        cancelUnlockAttempt(reason: "application-terminate")
        systemWakeTimer?.invalidate()
        screenStateTimer?.invalidate()
    }
}
