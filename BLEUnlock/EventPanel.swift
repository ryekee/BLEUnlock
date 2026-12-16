import SwiftUI

struct EventPanel: View {
    @ObservedObject var model: PanelModel
    let close: () -> Void

    private func icon(for event: String) -> String {
        switch event {
        case "event_locked", "event_lock_request", "event_manual": return "lock"
        case "event_unlocked", "event_unlock_request": return "lock.open"
        case "event_away", "event_lost": return "arrow.up.right"
        case "event_near": return "arrow.down.left"
        case "event_waiting": return "keyboard"
        case "event_script": return "terminal"
        case "event_failed", "event_script_failed": return "exclamationmark.triangle"
        case "event_saver", "event_wake": return "display"
        case "event_paused": return "pause"
        default: return "play"
        }
    }

    var body: some View {
        let entries = model.app.events.entries
        VStack(spacing: 12) {
            HStack {
                Button(action: close) {
                    Label(t("back"), systemImage: "chevron.left")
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
                                Image(systemName: icon(for: event.key))
                                    .foregroundColor(.accentColor).frame(width: 16)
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
