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

    private let transport = MidiTransportService()
    private var rttSumMs: Double = 0

    var avgRttMs: Double? {
        rttSamples > 0 ? rttSumMs / Double(rttSamples) : nil
    }

    var activeDestination: MidiEndpointInfo? {
        destinations.first { $0.id == selectedDestinationID && !$0.isOffline }
    }

    var isConnected: Bool {
        activeDestination != nil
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

    func selectDestination(_ id: MIDIEndpointRef) {
        transport.selectDestination(id)
    }

    func refreshEndpoints() {
        transport.refreshEndpoints(reason: "manualRefresh")
    }

    func updateSteering(_ value: Double) {
        steering = value
        transport.updateSteering(value, sendImmediately: streamRate == .off)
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
