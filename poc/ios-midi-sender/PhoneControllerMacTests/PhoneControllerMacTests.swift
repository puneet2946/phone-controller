import Testing
@testable import PhoneControllerMac

@MainActor
struct PhoneControllerMacTests {
    @Test func initialStateIsDisconnectedWithStrictUSBPolicy() {
        let viewModel = CompanionViewModel()

        #expect(viewModel.connectionState == .disconnected)
        #expect(viewModel.engineStatus == .standby)
        #expect(viewModel.transportPolicy == .usbCOnly)
        #expect(viewModel.settings.strictUSBOnlyEnforced == true)
        #expect(viewModel.midiOutputState == .ready)
        #expect(viewModel.keyboardOutputState == .ready)
        #expect(!viewModel.diagnostics.isEmpty)
    }

    @Test func previewPresetsTransitionAcrossAllRequiredLifecycleStates() {
        let viewModel = CompanionViewModel()

        viewModel.applyPreviewPreset(.connecting)
        #expect(viewModel.connectionState == .connecting(deviceName: "iPhone 15 Pro", stage: .socketTunnel))
        #expect(viewModel.engineStatus == .initializing)

        viewModel.applyPreviewPreset(.connected)
        if case .connected(let telemetry) = viewModel.connectionState {
            #expect(telemetry.deviceName == "iPhone 15 Pro")
            #expect(telemetry.packetRateHz == 120)
        } else {
            Issue.record("Expected connected state")
        }
        #expect(viewModel.midiOutputState == .streaming)
        #expect(viewModel.keyboardOutputState == .streaming)

        viewModel.applyPreviewPreset(.error)
        if case .error(let err) = viewModel.connectionState {
            #expect(err.code == "E-USB-02")
        } else {
            Issue.record("Expected error state")
        }
        #expect(viewModel.engineStatus == .fault("Session halted (E-USB-02)"))

        viewModel.applyPreviewPreset(.disconnected)
        #expect(viewModel.connectionState == .disconnected)
        #expect(viewModel.engineStatus == .standby)
        #expect(viewModel.midiOutputState == .ready)
    }

    @Test func outputMutingRespectsConnectionState() {
        let viewModel = CompanionViewModel(initialPreset: .connected)

        viewModel.setMidiOutputEnabled(false)
        #expect(viewModel.midiOutputState == .disabled)
        #expect(viewModel.midiStatusSummary == "Muted in Settings")

        viewModel.setMidiOutputEnabled(true)
        #expect(viewModel.midiOutputState == .streaming)

        viewModel.setKeyboardOutputEnabled(false)
        #expect(viewModel.keyboardOutputState == .disabled)

        viewModel.setKeyboardOutputEnabled(true)
        #expect(viewModel.keyboardOutputState == .streaming)
    }

    @Test func diagnosticsLogCapsAtMaximumEntriesAndFormatsReport() {
        let viewModel = CompanionViewModel()
        for index in 0..<120 {
            viewModel.log(severity: .info, subsystem: "Test", message: "Entry \(index)")
        }

        #expect(viewModel.diagnostics.count == 100)
        let report = viewModel.formattedDiagnosticReport()
        #expect(report.contains("PhoneControllerMac Diagnostics Report"))
        #expect(report.contains("USB-C ONLY"))

        viewModel.clearDiagnostics()
        #expect(viewModel.diagnostics.count == 1)
    }
}
