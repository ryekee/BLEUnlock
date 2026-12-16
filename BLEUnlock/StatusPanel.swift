// Adapted from KaanErgun, ts1/BLEUnlock PR #199 (8d551bf).
import SwiftUI

struct StatusPanel: View {
    enum Page { case status, behavior, settings, events }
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
            else if page == .events { page = .status }
            else { app.menuPopover.close() }
        }
    }

    private func content(signal: PanelSignal) -> some View {
        VStack(spacing: 14) {
            header(signal)
            HStack(spacing: 2) {
                tab(.status, t("panel_status"), .status)
                tab(.behavior, t("panel_behavior"), .behavior)
                tab(.settings, t("panel_settings"), .settings)
            }
            .padding(3)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
            Group {
                switch page {
                case .status: status
                case .events: EventPanel(model: model) { page = .status }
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
            case .confirming(_, let samples):
                badge("\(t("panel_confirming")) \(samples)/\(SignalWindow.requiredSamples)", .secondary)
            case .monitoring: badge(t("panel_monitoring"), .secondary)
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

    private func tab(_ id: Page, _ title: String, _ icon: PanelIcon) -> some View {
        let selected = page == id || (page == .events && id == .status)
        return Button {
            editingName = false
            page = id
            if focusedPage != nil { focusedPage = id }
        } label: {
            HStack(spacing: 5) {
                icon.image()
                Text(title).lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(selected ? accent : .secondary)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(selected ? accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedPage, equals: id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func saveName() {
        model.renameDevice(draft)
        editingName = false
    }

    private func deviceRow(_ row: DeviceListEntry) -> some View {
        let focused = row.id == app.focusedDevice
        return HStack(spacing: 6) {
            if focused && editingName {
                TextField(t("panel_rename"), text: $draft)
                    .focused($nameFocused)
                    .onAppear { nameFocused = true }
                    .onSubmit(saveName)
                Button(t("cancel")) { editingName = false }
                Button(t("panel_save"), action: saveName).buttonStyle(.borderedProminent)
            } else {
                Button {
                    editingName = false
                    app.focusedDevice = row.id
                    model.objectWillChange.send()
                } label: {
                    HStack(spacing: 7) {
                        PanelIcon.bluetooth.image()
                            .foregroundColor(focused ? accent : .secondary)
                        Text(verbatim: row.name).fontWeight(focused ? .semibold : .regular)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 2)
                        Circle().fill(ble.isNear(row.id) ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 6, height: 6).accessibilityHidden(true)
                        Text(verbatim: row.rssi.map { "\($0) dBm" } ?? "—")
                            .font(.callout.monospacedDigit()).foregroundColor(.secondary).fixedSize()
                    }
                    .frame(minHeight: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(focused ? .isSelected : [])
                .help(row.name)
                if focused {
                    Button {
                        draft = model.deviceName
                        editingName = true
                    } label: {
                        PanelIcon.pencil.label(t("panel_rename")).labelStyle(.iconOnly)
                            .frame(width: 20, height: 26)
                    }
                    .buttonStyle(.plain).help(t("panel_rename"))
                    Button {
                        app.removeFocusedDevice()
                        model.objectWillChange.send()
                    } label: {
                        PanelIcon.remove.label(t("remove_device")).labelStyle(.iconOnly)
                            .frame(width: 20, height: 26)
                    }
                    .buttonStyle(.plain).help(t("remove_device"))
                }
            }
        }
        .frame(minHeight: 36)
        .padding(.horizontal, 6)
        .background(focused && ble.ids.count > 1 ? accent.opacity(0.1) : .clear,
                    in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, -6)
    }

    @ViewBuilder private var deviceList: some View {
        let rows = app.deviceRows()
        if rows.count > 3 {
            ScrollView {
                VStack(spacing: 0) { ForEach(rows) { deviceRow($0) } }
                    .padding(.trailing, 6)
            }
            .frame(height: 114)
        } else {
            ForEach(rows) { deviceRow($0) }
        }
    }

    private func thresholdRow(departure: Bool) -> some View {
        let limits = app.thresholds
        let value = model.threshold(departure: departure)
        let title = t(departure ? "departure_threshold" : "arrival_threshold")
        func adjust(increasing: Bool) -> (() -> Void)? {
            guard let next = limits.next(forDeparture: departure, increasing: increasing) else { return nil }
            return { value.wrappedValue = next }
        }
        return HStack(spacing: 8) {
            (departure ? PanelIcon.away : .nearby).image()
                .foregroundColor(accent).frame(width: 16)
            Text(title).lineLimit(2)
            Spacer(minLength: 0)
            Button { model.pick(departure ? app.lockRSSIMenu : app.unlockRSSIMenu) } label: {
                HStack(spacing: 4) {
                    Text(verbatim: "\(value.wrappedValue) dBm").monospacedDigit()
                    chevron
                }
            }
            .buttonStyle(.plain)
            .fixedSize()
            Stepper(title, onIncrement: adjust(increasing: true), onDecrement: adjust(increasing: false))
                .labelsHidden().controlSize(.small)
                .accessibilityValue("\(value.wrappedValue) dBm")
        }
        .frame(minHeight: 36)
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            card {
                HStack {
                    Text(t("monitored_devices")).font(.headline)
                    Spacer()
                    Button {
                        editingName = false
                        model.pick(app.deviceMenu)
                    } label: {
                        PanelIcon.plus.label(t("add_device"))
                    }
                    .disabled(app.pausedUntil != nil)
                }
                .frame(minHeight: 34)
                if !ble.ids.isEmpty {
                    Divider()
                    deviceList
                }
                if ble.ids.count > 1 {
                    Picker(t("monitored_devices"), selection: model.rule) {
                        Text(t("group_all")).tag(GroupRule.all)
                        Text(t("group_any")).tag(GroupRule.any)
                    }
                    .labelsHidden().pickerStyle(.segmented).padding(.vertical, 6)
                }
            }

            if let id = app.focusedDevice {
                card {
                    let reading = ble.reading(id)
                    HStack {
                        PanelIcon.signal.image().foregroundColor(.secondary)
                        Text(t("panel_signal"))
                        if let reading {
                            Text(t(ble.isActive(id) ? "panel_active" : "panel_passive"))
                                .font(.caption).foregroundColor(.secondary)
                            Spacer()
                            ProgressView(value: Double(min(-30, max(-100, reading.rssi)) + 100) / 70)
                                .tint(accent).frame(maxWidth: 164).accessibilityHidden(true)
                        } else {
                            Spacer()
                            Text(t(ble.monitoringPaused ? "panel_paused" : "not_detected"))
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .frame(minHeight: 32)
                    Divider()
                    thresholdRow(departure: true)
                    Divider()
                    thresholdRow(departure: false)
                    Divider()
                    Button {
                        app.resetThresholds()
                        model.objectWillChange.send()
                    } label: {
                        PanelIcon.reset.label(t("reset_thresholds"), size: 14)
                    }
                    .controlSize(.small).frame(minHeight: 32)
                    .disabled(app.thresholds == Thresholds())
                }
                Text(t("panel_signal_hint")).font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            card {
                row(t("recent_events"), .history, nil, isMenu: false) {
                    editingName = false
                    page = .events
                }
            }
        }
    }

    private var behavior: some View {
        VStack(spacing: 10) {
            card {
                toggle(t("panel_lock"), .lock, #selector(AppDelegate.toggleAutoLock))
                Divider()
                choice(t("lock_delay"), .timer, duration(ble.proximityTimeout, app.lockDelayMenu), app.lockDelayMenu)
                Divider()
                choice(t("timeout"), .antenna,
                       duration(ble.signalTimeout, app.timeoutMenu), app.timeoutMenu)
                Divider()
                toggle(t("use_screensaver_to_lock"), .monitor, #selector(AppDelegate.toggleUseScreensaver))
                Divider()
                toggle(t("sleep_display"), .moon, #selector(AppDelegate.toggleSleepDisplay))
                    .disabled(app.prefs.bool(forKey: "screensaver"))
            }
            card {
                toggle(t("pause_now_playing"), .music, #selector(AppDelegate.togglePauseNowPlaying))
                Divider()
                toggle(t("notify_departure"), .bell, #selector(AppDelegate.toggleNotification))
                Divider()
                toggle(t("run_departure_script"), .terminal, #selector(AppDelegate.toggleDepartureScript))
            }
            card {
                toggle(t("wake_on_proximity"), .sun, #selector(AppDelegate.toggleWakeOnProximity))
                Divider()
                toggle(t("wake_without_unlocking"), .wakeOnly, #selector(AppDelegate.toggleWakeWithoutUnlocking))
                Divider()
                toggle(t("require_user_input"), .keyboard, #selector(AppDelegate.toggleRequireInput))
                    .disabled(app.prefs.bool(forKey: "wakeWithoutUnlocking"))
                    .help(t("input_help"))
            }
        }
    }

    private var settings: some View {
        VStack(spacing: 12) {
            card {
                toggle(t("passive_mode"), .radar, #selector(AppDelegate.togglePassiveMode))
                Divider()
                action(t("set_rssi_threshold"), .signal, "\(ble.thresholdRSSI) dBm",
                       app.setRSSIThreshold)
            }
            card {
                toggle(t("launch_at_login"), .login, #selector(AppDelegate.toggleLaunchAtLogin))
                Divider()
                action(t("set_password"), .key, nil, app.askPassword)
                Divider()
                action(t("unlock_permissions"), .permissions, nil, app.showUnlockPermissions)
                Divider()
                toggle(t("allow_platform_sso_unlock"), .account, #selector(AppDelegate.togglePlatformSSOUnlock))
                    .help(t("platform_sso_unlock_help"))
            }
            card {
                toggle(t("diagnostics"), .activity, #selector(AppDelegate.toggleDiagnostics))
                Divider()
                action(t("about"), .info, nil, app.showAboutBox)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { model.perform(app.lockNow) } label: {
                PanelIcon.lock.label(t("lock_now")).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            if app.pausedUntil != nil {
                Button { model.pause(minutes: 0) } label: {
                    PanelIcon.play.label(t("panel_resume")).labelStyle(.iconOnly)
                }
                .help(t("panel_resume"))
            } else if !ble.ids.isEmpty {
                Menu {
                    ForEach([5, 15, 30, 60], id: \.self) { minutes in
                        Button("\(minutes) " + t("minutes")) { model.pause(minutes: minutes) }
                    }
                } label: {
                    PanelIcon.pause.label(t("panel_pause")).labelStyle(.iconOnly)
                }
                .fixedSize()
                .help(t("panel_pause"))
            }
            Button { model.perform { NSApp.terminate(nil) } } label: {
                PanelIcon.power.label(t("quit")).labelStyle(.iconOnly)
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
        PanelIcon.choice.image(13).foregroundColor(.secondary)
    }

    private func duration(_ value: Double, _ menu: NSMenu) -> String {
        menu.item(withTag: Int(value))?.title ?? "\(Int(value)) \(t("seconds"))"
    }

    private func rowLabel(_ title: String, _ icon: PanelIcon) -> some View {
        HStack(spacing: 8) {
            icon.image(17).foregroundColor(.secondary)
            Text(title).fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
        }
    }

    private func toggle(_ title: String, _ icon: PanelIcon, _ action: Selector) -> some View {
        Toggle(isOn: model.binding(action)) {
            rowLabel(title, icon).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.small).font(.body).frame(minHeight: 32)
        .accessibilityLabel(title)
    }

    private func choice(_ title: String, _ icon: PanelIcon, _ value: String, _ menu: NSMenu) -> some View {
        row(title, icon, value, isMenu: true) { model.pick(menu) }
    }

    private func action(_ title: String, _ icon: PanelIcon, _ value: String?, _ action: @escaping () -> Void) -> some View {
        row(title, icon, value, isMenu: false) { model.perform(action) }
    }

    private func row(_ title: String, _ icon: PanelIcon, _ value: String?, isMenu: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                rowLabel(title, icon)
                Spacer(minLength: 0)
                if let value = value {
                    Text(value).monospacedDigit().foregroundColor(.secondary).fixedSize()
                }
                if isMenu { chevron }
                else { PanelIcon.forward.image(12).foregroundColor(.secondary) }
            }
            .frame(minHeight: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
