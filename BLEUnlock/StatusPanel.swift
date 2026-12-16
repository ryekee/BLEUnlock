// Adapted from KaanErgun, ts1/BLEUnlock PR #199 (8d551bf).
import SwiftUI

struct StatusPanel: View {
    enum Page { case status, behavior, settings }
    @State private var page = Page.status
    @FocusState private var focusedPage: Page?
    @State private var editingName = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool
    @ObservedObject var model: PanelModel
    private var app: AppDelegate { model.app }
    private var ble: BLE { app.ble }
    private var accent: Color { .accentColor }

    var body: some View {
        // Read one snapshot for the badge and meter. No polling while the popover is closed.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            content(signal: model.signal)
        }
        .fixedSize()
        .onExitCommand {
            if editingName { editingName = false }
            else { app.menuPopover.close() }
        }
    }

    private func content(signal: PanelSignal) -> some View {
        VStack(spacing: 14) {
            header(signal)
            HStack(spacing: 2) {
                tab(.status, t("panel_status"), "waveform")
                tab(.behavior, t("panel_behavior"), "slider.horizontal.3")
                tab(.settings, t("panel_settings"), "gearshape")
            }
            .padding(3)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
            Group {
                switch page {
                case .status: status(signal)
                case .behavior: behavior
                case .settings: settings
                }
            }
            footer
        }
        .padding(16)
        .frame(width: 364)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func header(_ signal: PanelSignal) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 32, height: 32)
            Text(verbatim: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "")
                .font(.system(size: 16, weight: .semibold))
            Spacer(minLength: 0)
            switch signal {
            case .paused: badge(t("panel_paused"), .orange)
            case .confirming: badge(t("panel_confirming"), .secondary)
            case .unavailable: badge(t("panel_bluetooth"), .orange)
            case .unconfigured: badge(t("device_not_set"), .secondary)
            case .waiting: badge(t("panel_waiting"), .secondary)
            case .lost: badge(t("not_detected"), .orange)
            case .nearby: badge(t("panel_nearby"), .green)
            case .away: badge(t("panel_away"), .orange)
            }
        }
    }

    private func badge(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            if let end = app.pausedUntil {
                Text(end, style: .timer).font(.caption).monospacedDigit().fixedSize()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(color.opacity(0.12), in: Capsule())
    }

    private func tab(_ id: Page, _ title: String, _ icon: String) -> some View {
        Button {
            editingName = false
            page = id
            if focusedPage != nil { focusedPage = id }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title).lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(page == id ? accent : .secondary)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(page == id ? accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedPage, equals: id)
        .accessibilityAddTraits(page == id ? .isSelected : [])
    }

    private func saveName() {
        model.renameDevice(draft)
        editingName = false
    }

    private var deviceRow: some View {
        HStack(spacing: 10) {
            if editingName {
                TextField(t("panel_rename"), text: $draft)
                    .focused($nameFocused)
                    .onAppear { nameFocused = true }
                    .onSubmit(saveName)
                Button(t("cancel")) { editingName = false }
                Button(t("panel_save"), action: saveName).buttonStyle(.borderedProminent)
            } else {
                Button { model.pick(app.deviceMenu) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(accent)
                            .frame(width: 38, height: 38)
                            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t("device")).font(.caption).foregroundColor(.secondary)
                            Text(verbatim: model.deviceName).font(.headline).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        chevron
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(t("panel_choose"))
                .disabled(app.pausedUntil != nil)
                if ble.monitoredUUID != nil {
                    Button {
                        draft = model.deviceName
                        editingName = true
                    } label: {
                        Label(t("panel_rename"), systemImage: "pencil")
                            .labelStyle(.iconOnly).frame(width: 24, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help(t("panel_rename"))
                }
            }
        }
        .frame(minHeight: 38)
        .padding(.vertical, 7)
    }

    private func status(_ signal: PanelSignal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            card {
                deviceRow
                if let reading = signal.reading {
                    Divider()
                    HStack {
                        Text(t("panel_signal"))
                        Text(ble.activeModeTimer != nil ? t("panel_active") : t("panel_passive"))
                            .font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Text(verbatim: "\(reading) dBm").monospacedDigit().fontWeight(.semibold)
                    }
                    .padding(.top, 10)
                    ProgressView(value: signal.fraction)
                        .tint(accent).padding(.top, 5).padding(.bottom, 9)
                        .accessibilityHidden(true)
                }
            }

            card {
                choice(t("panel_lock"), "lock", threshold(ble.lockRSSI, ble.LOCK_DISABLED), app.lockRSSIMenu)
                Divider()
                let wakeOnly = app.prefs.bool(forKey: "wakeWithoutUnlocking")
                let wakeOff = wakeOnly && !app.prefs.bool(forKey: "wakeOnProximity")
                let value = threshold(ble.unlockRSSI, ble.UNLOCK_DISABLED)
                choice(wakeOnly ? t("panel_wake") : t("panel_unlock"), wakeOnly ? "sun.max" : "lock.open",
                       wakeOff && ble.unlockRSSI != ble.UNLOCK_DISABLED ? "\(t("panel_off")) · \(value)" : value,
                       app.unlockRSSIMenu)
            }
            Text(t("panel_signal_hint")).font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var behavior: some View {
        VStack(spacing: 12) {
            card {
                choice(t("lock_delay"), "timer", duration(ble.proximityTimeout, app.lockDelayMenu), app.lockDelayMenu)
                Divider()
                choice(t("timeout"), "antenna.radiowaves.left.and.right",
                       duration(ble.signalTimeout, app.timeoutMenu), app.timeoutMenu)
            }
            card {
                toggle(t("wake_on_proximity"), #selector(AppDelegate.toggleWakeOnProximity))
                Divider()
                toggle(t("wake_without_unlocking"), #selector(AppDelegate.toggleWakeWithoutUnlocking))
                Divider()
                toggle(t("pause_now_playing"), #selector(AppDelegate.togglePauseNowPlaying))
                Divider()
                toggle(t("use_screensaver_to_lock"), #selector(AppDelegate.toggleUseScreensaver))
                Divider()
                toggle(t("sleep_display"), #selector(AppDelegate.toggleSleepDisplay))
            }
        }
    }

    private var settings: some View {
        VStack(spacing: 12) {
            card {
                toggle(t("passive_mode"), #selector(AppDelegate.togglePassiveMode))
                Divider()
                action(t("set_rssi_threshold"), "dot.radiowaves.left.and.right", "\(ble.thresholdRSSI) dBm",
                       app.setRSSIThreshold)
            }
            card {
                toggle(t("launch_at_login"), #selector(AppDelegate.toggleLaunchAtLogin))
                Divider()
                action(t("set_password"), "key", nil, app.askPassword)
                Divider()
                action(t("unlock_permissions"), "hand.raised", nil, app.showUnlockPermissions)
                Divider()
                toggle(t("allow_platform_sso_unlock"), #selector(AppDelegate.togglePlatformSSOUnlock))
                    .help(t("platform_sso_unlock_help"))
            }
            card {
                toggle(t("diagnostics"), #selector(AppDelegate.toggleDiagnostics))
                Divider()
                action(t("about"), "info.circle", nil, app.showAboutBox)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { model.perform(app.lockNow) } label: {
                Label(t("lock_now"), systemImage: "lock.fill").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            if app.pausedUntil != nil {
                Button { model.pause(minutes: 0) } label: {
                    Label(t("panel_resume"), systemImage: "play.fill").labelStyle(.iconOnly)
                }
                .help(t("panel_resume"))
            } else if ble.monitoredUUID != nil {
                Menu {
                    ForEach([5, 15, 30, 60], id: \.self) { minutes in
                        Button("\(minutes) " + t("minutes")) { model.pause(minutes: minutes) }
                    }
                } label: {
                    Label(t("panel_pause"), systemImage: "pause.fill").labelStyle(.iconOnly)
                }
                .fixedSize()
                .help(t("panel_pause"))
            }
            Button { model.perform { NSApp.terminate(nil) } } label: {
                Label(t("quit"), systemImage: "power").labelStyle(.iconOnly)
            }
            .help(t("quit"))
        }
        .controlSize(.large)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .padding(.horizontal, 13).padding(.vertical, 6)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.09)))
    }

    private var chevron: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
    }

    private func threshold(_ value: Int, _ disabled: Int) -> String {
        value == disabled ? t("panel_off") : "\(value) dBm"
    }

    private func duration(_ value: Double, _ menu: NSMenu) -> String {
        menu.item(withTag: Int(value))?.title ?? "\(Int(value)) \(t("seconds"))"
    }

    private func toggle(_ title: String, _ action: Selector) -> some View {
        Toggle(isOn: model.binding(action)) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch).controlSize(.small).font(.body).frame(minHeight: 37)
        .accessibilityLabel(title)
    }

    private func choice(_ title: String, _ icon: String, _ value: String, _ menu: NSMenu) -> some View {
        row(title, icon, value, isMenu: true) { model.pick(menu) }
    }

    private func action(_ title: String, _ icon: String, _ value: String?, _ action: @escaping () -> Void) -> some View {
        row(title, icon, value, isMenu: false) { model.perform(action) }
    }

    private func row(_ title: String, _ icon: String, _ value: String?, isMenu: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundColor(.secondary).frame(width: 18)
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let value = value {
                    Text(value).monospacedDigit().foregroundColor(.secondary).fixedSize()
                }
                if isMenu { chevron }
                else { Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary) }
            }
            .frame(minHeight: 38).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
