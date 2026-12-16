import SwiftUI

// Kubai Line outline templates. The 24-unit grid uses a 2-unit stroke, 2.5 for tab titles.
enum PanelIcon: String, CaseIterable {
    case status = "audio-lines", behavior = "sliders", settings
    case bluetooth, pencil, remove = "circle-minus", plus, signal, history
    case away = "arrow-up-right", nearby = "arrow-down-left", reset = "rotate-ccw"
    case choice = "chevrons-up-down", forward = "chevron-right", back = "chevron-left"
    case lock, unlock = "lock-open", timer, antenna, monitor, moon
    case music, bell, terminal, sun, wakeOnly = "shield-lock", keyboard
    case radar, login = "log-in", key, permissions = "shield-check", account = "user-check"
    case activity, info, warning = "triangle-alert", play, pause, power

    var asset: String { "kb-" + rawValue }

    func image(_ size: CGFloat = 16) -> some View {
        Image(decorative: asset)
            .renderingMode(.template)
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    func label(_ title: String, size: CGFloat = 16) -> some View {
        Label { Text(title) } icon: { image(size) }
    }
}
