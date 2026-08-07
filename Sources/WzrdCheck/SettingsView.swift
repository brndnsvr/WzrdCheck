import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    @State private var newHostText = ""
    @State private var addError: String?
    @State private var isValidating = false
    @State private var editTarget: MonitoredHost?
    @State private var sleepValueText = ""
    @State private var sleepFieldMessage: String?

    var body: some View {
        @Bindable var model = model

        Form {
            Section {
                ForEach(model.hosts) { host in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(host.config.address)
                            if let numeric = host.resolvedNumericHost,
                               numeric != host.config.address {
                                Text(numeric)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Edit") { editTarget = host }
                        Button {
                            model.removeHost(id: host.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .help("Stop monitoring \(host.config.address)")
                    }
                }

                HStack {
                    TextField("IP address or hostname", text: $newHostText)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .onSubmit(addHost)
                    if isValidating {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button("Add") { addHost() }
                        .disabled(
                            newHostText.trimmingCharacters(in: .whitespaces).isEmpty
                            || model.hosts.count >= AppModel.maxHosts
                            || isValidating
                        )
                }
                if let addError {
                    Text(addError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if model.hosts.count >= AppModel.maxHosts {
                    Text("Maximum of \(AppModel.maxHosts) hosts reached.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Hosts (\(model.hosts.count)/\(AppModel.maxHosts))")
            } footer: {
                Text("IPv4, IPv6, or hostname. Validated on entry.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Healthy sleep") {
                LabeledContent("Duration") {
                    HStack {
                        TextField("Duration", text: $sleepValueText)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                            .labelsHidden()
                            .onChange(of: sleepValueText) { _, newValue in
                                commitSleepValue(newValue)
                            }
                        Picker("Unit", selection: $model.settings.sleepUnit) {
                            ForEach(SleepUnit.allCases) { unit in
                                Text(unit.rawValue).tag(unit)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }
                }
                if let sleepFieldMessage {
                    Text(sleepFieldMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text("After two consecutive replies a host is trusted; probing pauses this long, then trust must be re-earned.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                if let launchError = model.launchAtLoginError {
                    Text(launchError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Toggle("Time-sensitive notifications", isOn: $model.settings.timeSensitiveAlerts)
                Text("Lets host-down alerts break through Focus. Requires the time-sensitive notifications entitlement in the app's provisioning.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear {
            sleepValueText = String(model.settings.sleepValue)
            sleepFieldMessage = nil
            model.refreshLaunchAtLogin()
        }
        .sheet(item: $editTarget) { host in
            EditHostSheet(host: host)
                .environment(model)
        }
    }

    /// Numeric-only, ASCII-only, clamped to 1...maxSleepValue. Invalid input
    /// keeps the previous effective value and says so instead of silently
    /// desyncing the field from the model.
    private func commitSleepValue(_ rawText: String) {
        let digits = rawText.filter { $0.isASCII && $0.isNumber }
        guard digits == rawText else {
            sleepValueText = digits // re-triggers onChange with clean input
            return
        }
        guard let value = Int(digits), value >= 1 else {
            sleepFieldMessage = "Enter a number of 1 or more — keeping \(model.settings.sleepValue)."
            return
        }
        guard value <= AppSettings.maxSleepValue else {
            sleepValueText = String(AppSettings.maxSleepValue) // re-triggers onChange
            return
        }
        sleepFieldMessage = nil
        model.settings.sleepValue = value
    }

    private func addHost() {
        guard !isValidating else { return }
        let candidate = newHostText
        addError = nil
        isValidating = true
        Task {
            do {
                try await model.addHost(candidate)
                newHostText = ""
            } catch {
                addError = error.localizedDescription
            }
            isValidating = false
        }
    }
}

struct EditHostSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let host: MonitoredHost

    @State private var text = ""
    @State private var validationError: String?
    @State private var isValidating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Host")
                .font(.headline)
            TextField("IP address or hostname", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .onSubmit(save)
            if let validationError {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        text.trimmingCharacters(in: .whitespaces).isEmpty || isValidating
                    )
            }
        }
        .padding(20)
        .onAppear { text = host.config.address }
    }

    private func save() {
        guard !isValidating else { return }
        validationError = nil
        isValidating = true
        Task {
            do {
                try await model.updateHost(id: host.id, address: text)
                dismiss()
            } catch {
                validationError = error.localizedDescription
            }
            isValidating = false
        }
    }
}
