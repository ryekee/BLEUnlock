import SwiftUI

struct EventPanel: View {
    @ObservedObject var model: PanelModel
    let close: () -> Void

    private func icon(for event: String) -> PanelIcon {
        switch event {
        case "event_locked", "event_lock_request", "event_manual": return .lock
        case "event_unlocked", "event_unlock_request": return .unlock
        case "event_away", "event_lost": return .away
        case "event_near": return .nearby
        case "event_waiting": return .keyboard
        case "event_script": return .terminal
        case "event_failed", "event_script_failed": return .warning
        case "event_saver": return .monitor
        case "event_wake": return .sun
        case "event_paused": return .pause
        default: return .play
        }
    }

    var body: some View {
        let entries = model.app.events.entries
        VStack(spacing: 12) {
            HStack {
                Button(action: close) {
                    PanelIcon.back.label(t("back"), size: 14)
                }
                Spacer()
                Text(t("recent_events")).font(.headline)
                Spacer()
                Button(t("clear_events")) {
                    model.app.events.clear()
                    model.objectWillChange.send()
                }
                .disabled(entries.isEmpty)
            }
            if entries.isEmpty {
                Text(t("no_events")).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 282)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(entries) { event in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                icon(for: event.key).image().foregroundColor(.accentColor)
                                    .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(t(event.key)).fixedSize(horizontal: false, vertical: true)
                                    if let detail = event.detail {
                                        Text(verbatim: detail).font(.caption).foregroundColor(.secondary)
                                            .lineLimit(2).truncationMode(.middle)
                                    }
                                }
                                Spacer(minLength: 0)
                                Text(event.date, format: .dateTime.hour().minute().second())
                                    .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                                    .fixedSize().help(event.date.formatted())
                            }
                            .padding(.vertical, 9)
                            Divider()
                        }
                    }
                    .padding(.trailing, 6)
                }
                .frame(height: 310)
            }
            Text(t("event_history_hint")).font(.caption).foregroundColor(.secondary)
        }
    }
}
