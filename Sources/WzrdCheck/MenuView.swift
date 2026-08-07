import SwiftUI
import WzrdCheckCore

struct MenuView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "wand.and.stars")
                Text("WzrdCheck")
                    .font(.headline)
                Spacer()
                Text(model.statusDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            if model.hosts.isEmpty {
                VStack(spacing: 8) {
                    Text("No hosts monitored")
                        .foregroundStyle(.secondary)
                    Button("Add a host…") { showSettings() }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                VStack(spacing: 10) {
                    ForEach(model.hosts) { host in
                        HostRow(host: host)
                    }
                }
                .padding(.vertical, 2)
            }

            Divider()

            HStack {
                Button("Settings…") { showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
        .padding(12)
        .frame(width: 340)
    }

    private func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }
}

struct HostRow: View {
    let host: MonitoredHost

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(host.config.address)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(host.stateLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if host.displayState == .down {
                        Button {
                            host.retryNow()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .disabled(!host.canRetryNow)
                        .help("Probe now")
                    }
                }
                detail
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var dotColor: Color {
        switch host.displayState {
        case .down:
            return .red
        case .up, .sleeping:
            // A trusted host mid-ladder at rung 2+ has missed replies.
            return (host.machine.currentRung ?? 1) >= 2 ? .orange : .green
        case .checking:
            // First contact: no verdict yet.
            return (host.machine.currentRung ?? 1) >= 2 ? .orange : .gray
        }
    }

    private var detail: Text {
        let base: Text
        if let repliedAt = host.lastReplyAt {
            base = Text("Reply \(Text(repliedAt, style: .relative)) ago · \(host.rttText)")
        } else {
            base = Text("No reply yet")
        }
        switch host.machine.mode {
        case .sleeping:
            if let wake = host.sleepUntil {
                return Text("\(base) · wakes in \(Text(wake, style: .relative))")
            }
        case .waitingRecheck:
            if let next = host.nextRecheckAt {
                return Text("\(base) · next probe in \(Text(next, style: .relative))")
            }
        case .probing:
            // Mid-walkout gap; cleared while a probe is actually in flight.
            if let next = host.nextProbeAt {
                return Text("\(base) · next probe in \(Text(next, style: .relative))")
            }
        default:
            break
        }
        return base
    }
}
