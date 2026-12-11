import CoreMIDI
import Foundation
import MidiReceiverCore
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class MidiSenderViewModel {
    // Transport mode & wired USB-C connection state
    var transportMode: TransportMode = .usbC {
        didSet {
            if transportMode == .usbMidi {
                usbTransport.stopListening()
                midiTransport.setStreamRate(.hz60)
            } else {
                midiTransport.setStreamRate(.off)
                usbTransport.startListening()
            }
        }
    }

    var pairingCodeInput = ""
    var isLoopbackListening = false
    var hasTunnelConnection = false
    var serverConnected = false
    var connectionMessage = "Starting USB-C listener on 127.0.0.1:47890..."
    var isConnecting = false

    // USB MIDI PoC diagnostics
    var destinations: [MidiEndpointInfo] = []
    var sources: [MidiEndpointInfo] = []
    var selectedDestinationID: MIDIEndpointRef = 0
    var streamRate: StreamRate = .off
    var sentPackets: UInt64 = 0
    var lastRttMs: Double?
    var minRttMs: Double?
    var maxRttMs: Double?
    var rttSamples = 0

    // Controller state
    var steering: Double = 0.0
    var throttle: Double = 0.0
    var brake: Double = 0.0
    var isPaused = false

    var keepScreenAwake = false {
        didSet {
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
            appendLog("Idle timer disabled: \(keepScreenAwake)")
        }
    }

    var logs: [String] = []
    var startupError: String?

    private let usbTransport = USBLoopbackTransport()
    private let midiTransport = MidiTransportService()
    private let tiltManager = TiltSteeringManager()
    private var rttSumMs: Double = 0

    var avgRttMs: Double? {
        rttSamples > 0 ? rttSumMs / Double(rttSamples) : nil
    }

    var activeDestination: MidiEndpointInfo? {
        destinations.first { $0.id == selectedDestinationID && !$0.isOffline }
    }

    var isConnected: Bool {
        switch transportMode {
        case .usbC:
            return serverConnected
        case .usbMidi:
            return activeDestination != nil
        }
    }

    var hasSavedSession: Bool {
        usbTransport.hasSavedSession
    }

    init() {
        wireUSBTransportCallbacks()
        wireMidiCallbacks()

        usbTransport.startListening()

        do {
            try midiTransport.start()
            appendLog("CoreMIDI client started")
        } catch {
            startupError = error.localizedDescription
            appendLog("CoreMIDI startup failed: \(error.localizedDescription)")
        }
    }

    private func wireUSBTransportCallbacks() {
        usbTransport.onStatusChanged = { [weak self] listening, tunnelOpen, connected, connecting, message in
            guard let self else { return }
            self.isLoopbackListening = listening
            self.hasTunnelConnection = tunnelOpen
            self.serverConnected = connected
            self.isConnecting = connecting
            self.connectionMessage = message
            if connected {
                self.pairingCodeInput = ""
            }
        }
        usbTransport.onLog = { [weak self] text in
            self?.appendLog(text)
        }
    }

    private func wireMidiCallbacks() {
        midiTransport.onEndpointsChanged = { [weak self] dests, srcs, selected in
            Task { @MainActor in
                self?.destinations = dests
                self?.sources = srcs
                self?.selectedDestinationID = selected
            }
        }

        midiTransport.onLog = { [weak self] message in
            Task { @MainActor in
                self?.appendLog(message)
            }
        }

        midiTransport.onSentCountUpdated = { [weak self] count in
            Task { @MainActor in
                self?.sentPackets = count
            }
        }

        midiTransport.onRttMeasured = { [weak self] note, rttMs in
            Task { @MainActor in
                guard let self else { return }
                self.lastRttMs = rttMs
                self.minRttMs = self.minRttMs.map { min($0, rttMs) } ?? rttMs
                self.maxRttMs = self.maxRttMs.map { max($0, rttMs) } ?? rttMs
                self.rttSumMs += rttMs
                self.rttSamples += 1
                self.appendLog(String(format: "RTT echo note=%u: %.2f ms", note, rttMs))
            }
        }
    }

    // MARK: - Connection Management

    func autoConnectIfPaired() {
        guard transportMode == .usbC else { return }
        usbTransport.startListening()
        usbTransport.autoResumeIfPossible()
    }

    func connectToServer() {
        transportMode = .usbC
        usbTransport.connect(pairingCode: pairingCodeInput)
    }

    func disconnectFromServer() {
        usbTransport.disconnect()
    }

    func forgetPairedSession() {
        usbTransport.forgetSession()
    }

    func selectDestination(_ id: MIDIEndpointRef) {
        midiTransport.selectDestination(id)
    }

    func refreshEndpoints() {
        midiTransport.refreshEndpoints(reason: "manualRefresh")
    }

    // MARK: - Motion & Controls

    func startTiltSteering() {
        guard tiltManager.isAvailable else {
            appendLog("Device Motion is unavailable")
            return
        }
        tiltManager.start { [weak self] newSteering in
            guard let self else { return }
            self.updateSteering(self.isPaused ? 0.0 : newSteering)
        }
    }

    func recalibrateSteering() {
        tiltManager.recalibrate()
        appendLog("Recalibrated tilt steering baseline")
    }

    func stopTiltSteering() {
        tiltManager.stop()
        updateSteering(0.0)
    }

    func updateSteering(_ value: Double) {
        let clamped = min(1.0, max(-1.0, value))
        steering = clamped
        pushCurrentControls(immediate: false)
    }

    func updatePressureControls(throttle newThrottle: Double, brake newBrake: Double) {
        throttle = min(1.0, max(0.0, newThrottle))
        brake = min(1.0, max(0.0, newBrake))
        pushCurrentControls(immediate: true)
    }

    func togglePause() {
        isPaused.toggle()
        sendAction(.pause)
        if isPaused {
            steering = 0.0
            throttle = 0.0
            brake = 0.0
            pushCurrentControls(immediate: true)
        }
    }

    func sendAction(_ action: ControllerAction) {
        switch transportMode {
        case .usbC:
            usbTransport.sendAction(action)
        case .usbMidi:
            midiTransport.sendAction(action)
        }
    }

    private func pushCurrentControls(immediate: Bool) {
        let snapshot = ControlsSnapshot(
            steering: steering,
            throttle: throttle,
            brake: brake
        )
        switch transportMode {
        case .usbC:
            if immediate {
                usbTransport.sendControls(snapshot)
            } else {
                usbTransport.updateLatestControls(snapshot)
            }
        case .usbMidi:
            midiTransport.updateControls(snapshot, sendImmediately: streamRate == .off)
        }
    }

    func setStreamRate(_ rate: StreamRate) {
        streamRate = rate
        midiTransport.setStreamRate(rate)
    }

    func sendPing() {
        midiTransport.sendPing()
    }

    func resetRttStats() {
        lastRttMs = nil
        minRttMs = nil
        maxRttMs = nil
        rttSumMs = 0
        rttSamples = 0
    }

    // MARK: - App Lifecycle

    func shutdown() {
        stopTiltSteering()
        usbTransport.stopListening()
        midiTransport.stop()
        keepScreenAwake = false
        appendLog("Controller transport shut down")
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            appendLog("ScenePhase -> active")
            if transportMode == .usbC {
                usbTransport.startListening()
                usbTransport.autoResumeIfPossible()
            }
            midiTransport.refreshEndpoints(reason: "sceneActive")

        case .inactive:
            appendLog("ScenePhase -> inactive")

        case .background:
            appendLog("ScenePhase -> background")
            steering = 0.0
            throttle = 0.0
            brake = 0.0
            usbTransport.stopListening()
            if streamRate != .off {
                setStreamRate(.off)
                appendLog("Background safety: continuous MIDI stream stopped")
            }

        @unknown default:
            appendLog("ScenePhase -> unknown")
        }
    }

    private func appendLog(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(formatter.string(from: Date()))] \(text)"
        logs.insert(line, at: 0)
        if logs.count > 25 {
            logs.removeLast(logs.count - 25)
        }
    }
}
