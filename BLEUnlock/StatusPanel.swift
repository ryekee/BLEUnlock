import AppKit
import SwiftUI

/// Fetch radio state only while the popover is on screen.
final class StatusPanel: NSObject, NSPopoverDelegate {
    struct Snapshot {
        let name: String?
        let rssi: Int?
        let lockRSSI: Int
        let unlockRSSI: Int
        let nearby: Bool
        let pausedUntil: Date?
        let bluetoothOn: Bool
        let passive: Bool
    }

    private let popover = NSPopover()

    func toggle(from button: NSStatusBarButton, snapshot: @escaping () -> Snapshot,
                rename: @escaping (String) -> Void, pause: @escaping (TimeInterval) -> Void,
                settings: @escaping () -> Void, lock: @escaping () -> Void) {
        if popover.isShown { close(); return }
        let panel = ProximityPanel(snapshot: snapshot, rename: rename, pause: pause,
                                   settings: dismissThen(settings), lock: dismissThen(lock))
        let controller = NSHostingController(rootView: panel)
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func dismissThen(_ action: @escaping () -> Void) -> () -> Void {
        { [weak self] in
            self?.close()
            DispatchQueue.main.async { action() }
        }
    }

    func close() { popover.performClose(nil) }

    func popoverDidClose(_ notification: Notification) {
        if !popover.isShown { popover.contentViewController = nil }
    }
}

private struct ProximityPanel: View {
    let snapshot: () -> StatusPanel.Snapshot
    let rename: (String) -> Void
    let pause: (TimeInterval) -> Void
    let settings: () -> Void
    let lock: () -> Void

    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    private func label(_ english: String, _ chinese: String) -> String {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? chinese : english
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let state = snapshot()
            let paused = (state.pausedUntil ?? .distantPast) > context.date
            VStack(alignment: .leading, spacing: 15) {
                header(state)
                signal(state, paused: paused)
                Divider()
                HStack {
                    if paused, let until = state.pausedUntil {
                        Button(action: { pause(0) }) {
                            Label(label("Resume", "恢复"), systemImage: "play.fill")
                        }
                        Text(until, style: .timer)
                            .monospacedDigit().foregroundColor(.secondary)
                    } else if state.name == nil {
                        Button(action: settings) {
                            Label(label("Choose Device…", "选择设备…"), systemImage: "plus")
                        }
                    } else {
                        Menu {
                            ForEach([5, 15, 30, 60], id: \.self) { minutes in
                                Button("\(minutes) " + label("minutes", "分钟")) {
                                    pause(TimeInterval(minutes * 60))
                                }
                            }
                        } label: {
                            Label(label("Pause", "暂停"), systemImage: "pause.fill")
                        }.fixedSize()
                    }
                    Spacer()
                    Button(action: lock) {
                        Label(label("Lock Now", "立即锁屏"), systemImage: "lock.fill")
                    }
                }
            }
            .padding(16)
            .frame(width: 336)
        }
    }

    private func header(_ state: StatusPanel.Snapshot) -> some View {
        HStack(spacing: 9) {
            if editing {
                TextField(label("Device name", "设备名称"), text: $draft)
                    .focused($focused)
                    .onSubmit(saveName)
                    .onExitCommand { editing = false }
                    .onAppear { focused = true }
                Button(label("Cancel", "取消")) { editing = false }
                Button(label("Save", "保存"), action: saveName).buttonStyle(.borderedProminent)
            } else {
                Text(state.name ?? label("No device selected", "未选择设备"))
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                if let name = state.name {
                    Button(action: { draft = name; editing = true }) {
                        Image(systemName: "pencil")
                    }.help(label("Rename device", "重命名设备"))
                     .accessibilityLabel(label("Rename device", "重命名设备"))
                }
                Spacer()
                Button(action: settings) {
                    Image(systemName: "slider.horizontal.3")
                }.help(label("Open classic menu", "打开经典菜单"))
                 .accessibilityLabel(label("Open classic menu", "打开经典菜单"))
            }
        }.buttonStyle(.plain).frame(height: 24)
    }

    private func saveName() {
        rename(String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64)))
        editing = false
    }

    private func signal(_ state: StatusPanel.Snapshot, paused: Bool) -> some View {
        let reading = state.bluetoothOn && state.name != nil && !paused ? state.rssi : nil
        let color: Color = paused ? .orange : (reading != nil && state.nearby ? .green : .secondary)
        return VStack(spacing: 11) {
            HStack(alignment: .center) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(reading.map(String.init) ?? "—")
                        .font(.system(size: 32, weight: .medium, design: .rounded))
                        .monospacedDigit()
                    Text("dBm").foregroundColor(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 7, height: 7)
                        Text(status(state, paused: paused)).fontWeight(.medium)
                    }
                    Text(state.passive ? label("Passive", "被动监听") : label("Active", "主动监测"))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            SignalTrack(reading: reading, lock: state.lockRSSI, unlock: state.unlockRSSI)
            HStack {
                threshold(label("Lock", "锁屏"), value: state.lockRSSI > -100 ? state.lockRSSI : nil,
                          icon: "lock.fill", color: .orange)
                Spacer()
                threshold(label("Near", "靠近"), value: state.unlockRSSI < 1 ? state.unlockRSSI : nil,
                          icon: "dot.radiowaves.left.and.right", color: .accentColor)
            }.font(.callout)
        }
    }

    private func status(_ state: StatusPanel.Snapshot, paused: Bool) -> String {
        if paused { return label("Paused", "已暂停") }
        if !state.bluetoothOn { return label("Bluetooth unavailable", "蓝牙不可用") }
        if state.name == nil { return label("Not monitoring", "未监测") }
        if state.rssi == nil { return label("No signal", "暂无信号") }
        return state.nearby ? label("Nearby", "在附近") : label("Not nearby", "不在附近")
    }

    private func threshold(_ title: String, value: Int?, icon: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundColor(value == nil ? .secondary : color)
            Text(title).foregroundColor(.secondary)
            Text(value.map(String.init) ?? label("Off", "关闭")).monospacedDigit()
        }
    }
}

private struct SignalTrack: View {
    let reading: Int?
    let lock: Int
    let unlock: Int

    var body: some View {
        GeometryReader { proxy in
            let x: (Int) -> CGFloat = { value in
                7 + (proxy.size.width - 14) * CGFloat(min(70, max(0, value + 100))) / 70
            }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2)).frame(height: 6)
                if lock > -100 {
                    Capsule().fill(Color.orange).frame(width: 3, height: 14).offset(x: x(lock) - 1.5)
                }
                if unlock < 1 {
                    Capsule().fill(Color.accentColor).frame(width: 3, height: 14).offset(x: x(unlock) - 1.5)
                }
                if let value = reading {
                    Circle().fill(Color.primary).frame(width: 12, height: 12)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        .offset(x: x(value) - 6)
                }
            }.frame(height: 16)
        }.frame(height: 16).accessibilityHidden(true)
    }
}
