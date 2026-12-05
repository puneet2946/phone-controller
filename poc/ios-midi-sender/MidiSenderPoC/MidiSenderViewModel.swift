import CoreMIDI
import Dispatch
import Foundation
import MidiReceiverCore
import Observation
import os
import SwiftUI
import UIKit

struct MidiEndpointInfo: Identifiable, Equatable, Sendable {
    let id: MIDIEndpointRef
    let uniqueID: Int32?
    let name: String
    let driver: String?
    let isOffline: Bool

    var isLikelyIDAM: Bool {
        name.localizedCaseInsensitiveContains("IDAM")
            || name.localizedCaseInsensitiveContains("Mac")
            || (driver?.localizedCaseInsensitiveContains("IDAM") ?? false)
    }
}

enum StreamRate: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case hz60 = 60
    case hz120 = 120

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .hz60: return "60 Hz"
        case .hz120: return "120 Hz"
        }
    }
}

private func monotonicNs() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}

private func midiStringProperty(_ object: MIDIObjectRef, property: CFString) -> String? {
    var unmanaged: Unmanaged<CFString>?
    let status = MIDIObjectGetStringProperty(object, property, &unmanaged)
    guard status == noErr, let cfStr = unmanaged?.takeRetainedValue() else {
        return nil
    }
    return cfStr as String
}

private func midiIntProperty(_ object: MIDIObjectRef, property: CFString) -> Int32? {
    var value: Int32 = 0
    let status = MIDIObjectGetIntegerProperty(object, property, &value)
    return status == noErr ? value : nil
}

private struct SenderSharedState: Sendable {
    var selectedDestination: MIDIEndpointRef = 0
    var currentSteering: Double = 0.0
    var streamRate: StreamRate = .off
    var sentPacketCount: UInt64 = 0
    var nextPingNote: UInt8 = 60
    var pendingPingStartNs: [UInt8: UInt64] = [:]
    var connectedSources: Set<MIDIEndpointRef> = []
}

final class MidiTransportService: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: SenderSharedState())
    private let sendQueue = DispatchQueue(label: "com.phonecontroller.poc.midisend", qos: .userInteractive)

    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var outputPort = MIDIPortRef()
    private var streamTimer: DispatchSourceTimer?

    var onEndpointsChanged: (@Sendable ([MidiEndpointInfo], [MidiEndpointInfo], MIDIEndpointRef) -> Void)?
    var onLog: (@Sendable (String) -> Void)?
    var onRttMeasured: (@Sendable (UInt8, Double) -> Void)?
    var onSentCountUpdated: (@Sendable (UInt64) -> Void)?

    func start() throws {
        let clientStatus = MIDIClientCreateWithBlock("PhoneControllerIOSPoC" as CFString, &client) {
            [weak self] notificationPtr in
            self?.handleNotification(notificationPtr)
        }
        guard clientStatus == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(clientStatus))
        }

        let inputStatus = MIDIInputPortCreateWithProtocol(
            client,
            "IOSPoCInput" as CFString,
            ._1_0,
            &inputPort
        ) { [weak self] eventListPtr, _ in
            self?.handleIncomingEventList(eventListPtr)
        }
        guard inputStatus == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(inputStatus))
        }

        let outputStatus = MIDIOutputPortCreate(client, "IOSPoCOutput" as CFString, &outputPort)
        guard outputStatus == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(outputStatus))
        }

        refreshEndpoints(reason: "startup")
    }

    func stop() {
        sendQueue.sync {
            streamTimer?.cancel()
            streamTimer = nil
        }
        if inputPort != 0 {
            MIDIPortDispose(inputPort)
            inputPort = 0
        }
        if outputPort != 0 {
            MIDIPortDispose(outputPort)
            outputPort = 0
        }
        if client != 0 {
            MIDIClientDispose(client)
            client = 0
        }
    }

    func selectDestination(_ endpoint: MIDIEndpointRef) {
        state.withLock { $0.selectedDestination = endpoint }
        refreshEndpoints(reason: "manualSelect")
    }

    func updateSteering(_ value: Double, sendImmediately: Bool) {
        state.withLock { $0.currentSteering = value }
        if sendImmediately {
            sendCurrentSteering()
        }
    }

    func setStreamRate(_ rate: StreamRate) {
        state.withLock { $0.streamRate = rate }
        sendQueue.async { [weak self] in
            self?.reconfigureTimer(rate: rate)
        }
    }

    func sendPing() {
        let note = state.withLock { s -> UInt8 in
            let current = s.nextPingNote
            s.nextPingNote = current >= 71 ? 60 : current + 1
            s.pendingPingStartNs[current] = monotonicNs()
            return current
        }

        let word = Midi1UmpCodec.encodeNoteOnWord(channel: 0, note: note, velocity: 127)
        if sendWord(word) {
            onLog?("Sent Ping NoteOn note=\(note)")
        } else {
            state.withLock { _ = $0.pendingPingStartNs.removeValue(forKey: note) }
            onLog?("Ping failed: no online MIDI destination selected")
        }
    }

    private func reconfigureTimer(rate: StreamRate) {
        streamTimer?.cancel()
        streamTimer = nil

        guard rate != .off else {
            onLog?("Continuous stream stopped")
            return
        }

        let intervalNs = Int(1_000_000_000 / rate.rawValue)
        let timer = DispatchSource.makeTimerSource(queue: sendQueue)
        timer.schedule(
            deadline: .now(),
            repeating: .nanoseconds(intervalNs),
            leeway: .microseconds(250)
        )
        timer.setEventHandler { [weak self] in
            self?.sendCurrentSteering()
        }
        timer.resume()
        streamTimer = timer
        onLog?("Started continuous PitchBend stream at \(rate.label)")
    }

    private func sendCurrentSteering() {
        let steering = state.withLock { $0.currentSteering }
        let word = Midi1UmpCodec.encodePitchBendWord(channel: 0, normalized: steering)
        _ = sendWord(word)
    }

    @discardableResult
    private func sendWord(_ word: UInt32) -> Bool {
        let dest = state.withLock { $0.selectedDestination }
        guard dest != 0, outputPort != 0 else { return false }

        var list = MIDIEventList()
        let pkt = MIDIEventListInit(&list, ._1_0)
        var mutableWord = word
        _ = withUnsafePointer(to: &mutableWord) { ptr in
            MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, pkt, 0, 1, ptr)
        }

        let status = MIDISendEventList(outputPort, dest, &list)
        if status == noErr {
            let total = state.withLock { s -> UInt64 in
                s.sentPacketCount += 1
                return s.sentPacketCount
            }
            if total % 15 == 0 || total < 10 {
                onSentCountUpdated?(total)
            }
            return true
        } else {
            onLog?("MIDISendEventList error: OSStatus \(status)")
            return false
        }
    }

    private func handleNotification(
        _ notificationPtr: UnsafePointer<MIDINotification>
    ) {
        switch notificationPtr.pointee.messageID {
        case .msgObjectAdded:
            onLog?("CoreMIDI: object added")
            refreshEndpoints(reason: "objectAdded")

        case .msgObjectRemoved:
            onLog?("CoreMIDI: object removed")
            refreshEndpoints(reason: "objectRemoved")

        case .msgSetupChanged:
            onLog?("CoreMIDI: setup changed")
            refreshEndpoints(reason: "setupChanged")

        case .msgPropertyChanged:
            notificationPtr.withMemoryRebound(
                to: MIDIObjectPropertyChangeNotification.self,
                capacity: 1
            ) { ptr in
                let event = ptr.pointee
                let name = event.propertyName.takeUnretainedValue() as String

                if name == (kMIDIPropertyOffline as String) {
                    onLog?("CoreMIDI: offline property changed")
                    refreshEndpoints(reason: "offlineChanged")
                }
            }

        default:
            break
        }
    }

    private func handleIncomingEventList(_ eventListPtr: UnsafePointer<MIDIEventList>) {
        let nowNs = monotonicNs()
        for packet in eventListPtr.unsafeSequence() {
            let words = MIDIEventPacket.WordCollection(packet)
            guard let firstWord = words.first,
                  let event = Midi1UmpCodec.decodeWord(firstWord)
            else { continue }

            if case let .noteOn(_, note, _) = event {
                let startNs = state.withLock { $0.pendingPingStartNs.removeValue(forKey: note) }
                if let startNs, nowNs >= startNs {
                    let rttMs = Double(nowNs - startNs) / 1_000_000.0
                    onRttMeasured?(note, rttMs)
                }
            }
        }
    }

    func refreshEndpoints(reason: String) {
        let destinations = (0..<MIDIGetNumberOfDestinations()).compactMap { idx -> MidiEndpointInfo? in
            let ep = MIDIGetDestination(idx)
            guard ep != 0 else { return nil }
            return makeInfo(ep, fallbackName: "Destination \(idx)")
        }

        let sources = (0..<MIDIGetNumberOfSources()).compactMap { idx -> MidiEndpointInfo? in
            let ep = MIDIGetSource(idx)
            guard ep != 0 else { return nil }
            return makeInfo(ep, fallbackName: "Source \(idx)")
        }

        // Connect input port to all online sources so Mac NoteOn echo can arrive back for RTT.
        let onlineSourceIDs = Set(sources.filter { !$0.isOffline }.map(\.id))
        let (toConnect, toDisconnect) = state.withLock { s -> ([MIDIEndpointRef], [MIDIEndpointRef]) in
            let add = onlineSourceIDs.subtracting(s.connectedSources)
            let remove = s.connectedSources.subtracting(onlineSourceIDs)
            s.connectedSources = onlineSourceIDs
            return (Array(add), Array(remove))
        }
        for ep in toConnect {
            MIDIPortConnectSource(inputPort, ep, nil)
        }
        for ep in toDisconnect {
            MIDIPortDisconnectSource(inputPort, ep)
        }

        // Auto-select an online IDAM destination if current selection is absent or offline.
        let selected = state.withLock { s -> MIDIEndpointRef in
            let currentOnline = destinations.first { $0.id == s.selectedDestination && !$0.isOffline }
            if let currentOnline {
                return currentOnline.id
            }
            let preferred = destinations.first { !$0.isOffline && $0.isLikelyIDAM }
                ?? destinations.first { !$0.isOffline }
            s.selectedDestination = preferred?.id ?? 0
            return s.selectedDestination
        }

        onEndpointsChanged?(destinations, sources, selected)
    }

    private func makeInfo(_ ep: MIDIEndpointRef, fallbackName: String) -> MidiEndpointInfo {
        let name = midiStringProperty(ep, property: kMIDIPropertyDisplayName)
            ?? midiStringProperty(ep, property: kMIDIPropertyName)
            ?? fallbackName
        let driver = midiStringProperty(ep, property: kMIDIPropertyDriverOwner)
        let uniqueID = midiIntProperty(ep, property: kMIDIPropertyUniqueID)
        let isOffline = (midiIntProperty(ep, property: kMIDIPropertyOffline) ?? 0) != 0
        return MidiEndpointInfo(
            id: ep,
            uniqueID: uniqueID,
            name: name,
            driver: driver,
            isOffline: isOffline
        )
    }
}

@MainActor
@Observable
final class MidiSenderViewModel {
    var destinations: [MidiEndpointInfo] = []
    var sources: [MidiEndpointInfo] = []
    var selectedDestinationID: MIDIEndpointRef = 0
    var steering: Double = 0.0
    var streamRate: StreamRate = .off
    var sentPackets: UInt64 = 0
    var keepScreenAwake = false {
        didSet {
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
            appendLog("Idle timer disabled: \(keepScreenAwake)")
        }
    }

    var lastRttMs: Double?
    var minRttMs: Double?
    var maxRttMs: Double?
    var rttSamples = 0
    var logs: [String] = []
    var startupError: String?

    var serverHost = UserDefaults.standard.string(forKey: "PhoneController.serverHost")
        ?? "10.7.31.10"
    var pairingCodeInput = ""
    var serverConnected = false
    var connectionMessage = "Not connected"
    var isConnecting = false

    @ObservationIgnored
    private var webSocket: URLSessionWebSocketTask?

    @ObservationIgnored
    private var heartbeatTask: Task<Void, Never>?

    @ObservationIgnored
    private var receiveTask: Task<Void, Never>?

    @ObservationIgnored
    private var sessionToken = UserDefaults.standard.string(
        forKey: "PhoneController.sessionToken"
    )

    private var controlThrottle = 0.0
    private var controlBrake = 0.0
    private var controlSequence = 0

    private let transport = MidiTransportService()
    private var rttSumMs: Double = 0

    var avgRttMs: Double? {
        rttSamples > 0 ? rttSumMs / Double(rttSamples) : nil
    }

    var activeDestination: MidiEndpointInfo? {
        destinations.first { $0.id == selectedDestinationID && !$0.isOffline }
    }

    var isConnected: Bool {
        serverConnected
    }

    var hasSavedSession: Bool {
        sessionToken != nil
    }

    func autoConnectIfPaired() {
        guard sessionToken != nil, !serverConnected, !isConnecting else { return }
        connectToServer()
    }

    init() {
        transport.onEndpointsChanged = { [weak self] dests, srcs, selected in
            Task { @MainActor in
                self?.destinations = dests
                self?.sources = srcs
                self?.selectedDestinationID = selected
            }
        }

        transport.onLog = { [weak self] message in
            Task { @MainActor in
                self?.appendLog(message)
            }
        }

        transport.onSentCountUpdated = { [weak self] count in
            Task { @MainActor in
                self?.sentPackets = count
            }
        }

        transport.onRttMeasured = { [weak self] note, rttMs in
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

        do {
            try transport.start()
            appendLog("CoreMIDI client started")
        } catch {
            startupError = error.localizedDescription
            appendLog("CoreMIDI startup failed: \(error.localizedDescription)")
        }
    }

    func connectToServer() {
        guard !isConnecting else { return }

        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            connectionMessage = "Enter your Mac's IP address."
            return
        }

        guard sessionToken != nil || pairingCodeInput.count == 6 else {
            connectionMessage = "Enter the six-digit pairing code."
            return
        }

        UserDefaults.standard.set(host, forKey: "PhoneController.serverHost")
        isConnecting = true
        connectionMessage = "Connecting to Mac..."

        Task { @MainActor in
            await establishServerConnection(host: host)
        }
    }

    private func establishServerConnection(host: String) async {
        disconnectSocketOnly()

        guard let url = URL(string: "ws://\(host):8080") else {
            isConnecting = false
            connectionMessage = "Invalid Mac IP address."
            return
        }

        let task = URLSession.shared.webSocketTask(with: url)
        webSocket = task
        task.resume()

        do {
            try await sendJSON([
                "type": "hello",
                "protocolVersion": 1
            ], using: task)

            let hello = try await receiveJSON(from: task)
            guard hello["type"] as? String == "helloResult",
                  hello["accepted"] as? Bool == true else {
                throw ConnectionError.handshakeRejected(
                    hello["reason"] as? String ?? "Protocol handshake failed."
                )
            }

            if let token = sessionToken {
                try await sendJSON([
                    "type": "resume",
                    "sessionToken": token
                ], using: task)
            } else {
                try await sendJSON([
                    "type": "pair",
                    "pairingCode": pairingCodeInput
                ], using: task)
            }

            let auth = try await receiveJSON(from: task)
            let authType = auth["type"] as? String

            guard auth["accepted"] as? Bool == true,
                  authType == "pairResult" || authType == "resumeResult" else {
                throw ConnectionError.authenticationRejected(
                    auth["reason"] as? String ?? "Pairing or session resume failed."
                )
            }

            if authType == "pairResult",
               let token = auth["sessionToken"] as? String {
                sessionToken = token
                UserDefaults.standard.set(
                    token,
                    forKey: "PhoneController.sessionToken"
                )
                pairingCodeInput = ""
            }

            let status = try await receiveJSON(from: task)
            guard status["type"] as? String == "status",
                  status["connected"] as? Bool == true else {
                throw ConnectionError.handshakeRejected(
                    status["message"] as? String ?? "Server did not confirm connection."
                )
            }

            serverConnected = true
            isConnecting = false
            connectionMessage = "Connected to Mac"
            controlSequence = 0
            appendLog("Authenticated with Mac server")

            heartbeatTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self else { break }
                    await self.sendControlSnapshot()
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }

            receiveTask = Task { @MainActor [weak self] in
                await self?.listenForServerMessages(using: task)
            }
        } catch {
            task.cancel(with: .goingAway, reason: nil)
            if webSocket === task {
                webSocket = nil
            }
            serverConnected = false
            isConnecting = false
            connectionMessage = error.localizedDescription
            appendLog("Server connection failed: \(error.localizedDescription)")
        }
    }

    private enum ConnectionError: LocalizedError {
        case handshakeRejected(String)
        case authenticationRejected(String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .handshakeRejected(let message),
                 .authenticationRejected(let message):
                return message
            case .invalidResponse:
                return "Received an invalid server response."
            }
        }
    }

    private func sendJSON(
        _ object: [String: Any],
        using task: URLSessionWebSocketTask
    ) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let string = String(data: data, encoding: .utf8) else {
            throw ConnectionError.invalidResponse
        }
        try await task.send(.string(string))
    }

    private func receiveJSON(
        from task: URLSessionWebSocketTask
    ) async throws -> [String: Any] {
        let message = try await task.receive()
        let data: Data

        switch message {
        case .string(let string):
            data = Data(string.utf8)
        case .data(let receivedData):
            data = receivedData
        @unknown default:
            throw ConnectionError.invalidResponse
        }

        guard let object = try JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            throw ConnectionError.invalidResponse
        }
        return object
    }

    private func sendControlSnapshot() async {
        guard serverConnected, let task = webSocket else { return }

        controlSequence += 1
        let snapshot: [String: Any] = [
            "type": "controls",
            "sequence": controlSequence,
            "state": [
                "steering": steering,
                "throttle": controlThrottle,
                "brake": controlBrake
            ]
        ]

        do {
            try await sendJSON(snapshot, using: task)
        } catch {
            handleSocketFailure(error)
        }
    }

    func updatePressureControls(throttle: Double, brake: Double) {
        controlThrottle = min(1, max(0, throttle))
        controlBrake = min(1, max(0, brake))
    }

    func sendAction(_ action: String) {
        guard serverConnected, let task = webSocket else { return }

        let message: [String: Any] = [
            "type": "action",
            "actionId": UUID().uuidString,
            "action": action
        ]

        Task {
            do {
                try await sendJSON(message, using: task)
            } catch {
                handleSocketFailure(error)
            }
        }
    }

    private func listenForServerMessages(
        using task: URLSessionWebSocketTask
    ) async {
        while !Task.isCancelled {
            do {
                let message = try await receiveJSON(from: task)
                if message["type"] as? String == "status",
                   message["connected"] as? Bool == false {
                    serverConnected = false
                    connectionMessage = "Mac server disconnected"
                    break
                }
                if message["type"] as? String == "error" {
                    connectionMessage = message["message"] as? String
                        ?? "Server reported an error."
                }
            } catch {
                handleSocketFailure(error)
                break
            }
        }
    }

    private func handleSocketFailure(_ error: Error) {
        guard serverConnected || isConnecting else { return }
        serverConnected = false
        isConnecting = false
        connectionMessage = "Connection lost: \(error.localizedDescription)"
        heartbeatTask?.cancel()
        heartbeatTask = nil
        appendLog(connectionMessage)
    }

    private func disconnectSocketOnly() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocket?.cancel(with: .goingAway, reason: nil)
        webSocket = nil
        serverConnected = false
    }

    func disconnectFromServer() {
        disconnectSocketOnly()
        isConnecting = false
        connectionMessage = "Disconnected"
        appendLog("Disconnected from Mac server")
    }

    func forgetPairedSession() {
        disconnectFromServer()
        sessionToken = nil
        UserDefaults.standard.removeObject(forKey: "PhoneController.sessionToken")
        connectionMessage = "Pairing cleared. Enter a new code."
    }

    func selectDestination(_ id: MIDIEndpointRef) {
        transport.selectDestination(id)
    }

    func refreshEndpoints() {
        transport.refreshEndpoints(reason: "manualRefresh")
    }

    func updateSteering(_ value: Double) {
        steering = min(1, max(-1, value))
        transport.updateSteering(steering, sendImmediately: streamRate == .off)
    }

    func setStreamRate(_ rate: StreamRate) {
        streamRate = rate
        transport.setStreamRate(rate)
    }

    func sendPing() {
        transport.sendPing()
    }

    func resetRttStats() {
        lastRttMs = nil
        minRttMs = nil
        maxRttMs = nil
        rttSumMs = 0
        rttSamples = 0
    }
    func shutdown() {
        disconnectFromServer()
        transport.stop()
        keepScreenAwake = false
        appendLog("CoreMIDI transport shut down")
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            appendLog("ScenePhase -> active")
            transport.refreshEndpoints(reason: "sceneActive")
        case .inactive:
            appendLog("ScenePhase -> inactive")
        case .background:
            appendLog("ScenePhase -> background")
            disconnectFromServer()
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
