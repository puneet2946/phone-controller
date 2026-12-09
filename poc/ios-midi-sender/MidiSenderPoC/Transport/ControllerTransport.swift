import Foundation
import MidiReceiverCore

enum TransportMode: String, CaseIterable, Identifiable, Sendable {
    case wifiWebSocket = "Wi-Fi"
    case usbMidi = "USB MIDI"

    var id: String { rawValue }
}

@MainActor
protocol ControllerTransport: AnyObject {
    func sendControls(_ snapshot: ControlsSnapshot)
    func sendAction(_ action: ControllerAction)
    func disconnect()
}
