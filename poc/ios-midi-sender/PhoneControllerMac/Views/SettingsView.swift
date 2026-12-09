import SwiftUI

struct SettingsView: View {
    @Bindable var model: CompanionViewModel

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("General", systemImage: "slider.horizontal.3")
                }

            outputsTab
                .tabItem {
                    Label("Outputs", systemImage: "pianokeys")
                }

            transportTab
                .tabItem {
                    Label("Transport", systemImage: "cable.connector")
                }
        }
        .padding(20)
        .frame(width: 500, height: 340)
        .preferredColorScheme(.dark)
    }

    private var generalTab: some View {
        Form {
            Section("Controller Engine") {
                Toggle("Auto-start processing engines on launch", isOn: $model.settings.autoArmEngineOnConnect)
                Toggle("Capture verbose diagnostic events", isOn: $model.settings.showVerboseDiagnostics)
            }

            Section("Telemetry") {
                Picker("Target Input Cadence", selection: $model.settings.telemetryRefreshRateHz) {
                    Text("60 Hz").tag(60)
                    Text("120 Hz").tag(120)
                }
                .pickerStyle(.segmented)
            }
        }
        .formStyle(.grouped)
    }

    private var outputsTab: some View {
        Form {
            Section("CoreMIDI Virtual Source") {
                Toggle(
                    "Enable Virtual MIDI Output (\"\(model.midiEndpointName)\")",
                    isOn: Binding(
                        get: { model.settings.midiOutputEnabled },
                        set: { model.setMidiOutputEnabled($0) }
                    )
                )

                Picker("MIDI Channel", selection: $model.settings.midiChannel) {
                    ForEach(1...16, id: \.self) { channel in
                        Text("Channel \(channel)").tag(channel)
                    }
                }
                .disabled(!model.settings.midiOutputEnabled)
            }

            Section("Keyboard HID Bridge") {
                Toggle(
                    "Enable Keyboard Action Output (DRS / Gear Shifts)",
                    isOn: Binding(
                        get: { model.settings.keyboardOutputEnabled },
                        set: { model.setKeyboardOutputEnabled($0) }
                    )
                )

                LabeledContent("Accessibility Authorization") {
                    HStack(spacing: 8) {
                        Text(model.lifecycleManager.accessibilityTrusted ? "Granted" : "Required for CGEvent")
                            .font(.caption)
                            .foregroundStyle(model.lifecycleManager.accessibilityTrusted ? MotorsportTheme.emerald : MotorsportTheme.amber)

                        Button("Refresh") {
                            model.lifecycleManager.refreshAccessibilityStatus()
                        }
                        .controlSize(.small)

                        if !model.lifecycleManager.accessibilityTrusted {
                            Button("Open Settings") {
                                PermissionsInspector.openAccessibilitySettings()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var transportTab: some View {
        Form {
            Section("Wired Transport Policy") {
                LabeledContent("Transport Mode") {
                    Text("USB-C Direct Only")
                        .fontWeight(.semibold)
                        .foregroundStyle(MotorsportTheme.gold)
                }

                LabeledContent("Wi-Fi Fallback") {
                    Text("Disabled by Architecture")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Text("PhoneControllerMac enforces a wired USB-C link via Apple USB multiplexing to ensure deterministic latency and avoid wireless jitter.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
