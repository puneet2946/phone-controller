import SwiftUI

struct DiagnosticsView: View {
    @Bindable var model: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            previewStateInspector
            transportSpecCard
            eventLogSection
            footerActions
        }
        .padding(22)
        .frame(width: 640, height: 520)
        .background(MotorsportTheme.obsidian)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Diagnostics & Transport Inspector")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(MotorsportTheme.textPrimary)

                Text("Inspect connection states, USB-C transport policy, and output readiness.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(MotorsportTheme.textSecondary)
            }

            Spacer()

            Button("Done") {
                dismiss()
            }
            .buttonStyle(MotorsportActionButtonStyle(prominent: false))
            .keyboardShortcut(.cancelAction)
        }
    }

    private var previewStateInspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("CONNECTION STATE PREVIEW")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(MotorsportTheme.gold)

                Spacer()

                Text("Phase 2 UI Shell")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MotorsportTheme.textMuted)
            }

            Picker("Preview Connection State", selection: Binding(
                get: { model.activePreset },
                set: { model.applyPreviewPreset($0) }
            )) {
                ForEach(PreviewConnectionPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(14)
        .carbonPanel(cornerRadius: 12)
    }

    private var transportSpecCard: some View {
        HStack(spacing: 16) {
            specItem(title: "Transport", value: "USB-C Direct Only")
            Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
            specItem(title: "Wi-Fi Fallback", value: "Disabled")
            Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
            specItem(title: "MIDI Destination", value: "\"\(model.midiEndpointName)\" Ch \(model.settings.midiChannel)")
            Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
            specItem(title: "USB Mux / Engine", value: "Phases 3–4")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .carbonPanel(cornerRadius: 12)
    }

    private func specItem(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(MotorsportTheme.textMuted)

            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MotorsportTheme.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var eventLogSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("EVENT LOG")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(MotorsportTheme.textMuted)

                Spacer()

                Text("\(model.diagnostics.count) entries")
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(MotorsportTheme.textMuted)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.diagnostics) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            Text(Self.timeFormatter.string(from: entry.timestamp))
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundStyle(MotorsportTheme.textMuted)

                            Text(entry.severity.rawValue)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(entry.severity.color)
                                .frame(width: 42, alignment: .leading)

                            Text(entry.subsystem)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(MotorsportTheme.textSecondary)
                                .frame(width: 78, alignment: .leading)

                            Text(entry.message)
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundStyle(MotorsportTheme.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(MotorsportTheme.chassis)
                        )
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .carbonPanel(cornerRadius: 12)
        }
    }

    private var footerActions: some View {
        HStack {
            Button("Clear Log") {
                model.clearDiagnostics()
            }
            .buttonStyle(MotorsportActionButtonStyle(prominent: false))

            Spacer()

            Button("Copy Diagnostic Report") {
                model.copyDiagnosticsToPasteboard()
            }
            .buttonStyle(MotorsportActionButtonStyle(prominent: true))
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
