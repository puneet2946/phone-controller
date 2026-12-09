import CoreMIDI
import Dispatch
import Foundation
import MidiReceiverCore
import os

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
    var latestControls: ControlsSnapshot = .neutral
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

    func updateControls(_ snapshot: ControlsSnapshot, sendImmediately: Bool) {
        state.withLock { $0.latestControls = snapshot }
        if sendImmediately {
            sendCurrentControls()
        }
    }

    func sendAction(_ action: ControllerAction) {
        let note = ControllerMidiMapping.note(for: action)
        _ = sendWord(
            Midi1UmpCodec.encodeNoteOnWord(
                channel: ControllerMidiMapping.channel,
                note: note,
                velocity: 100
            )
        )
        sendQueue.asyncAfter(deadline: .now() + .milliseconds(80)) { [weak self] in
            _ = self?.sendWord(
                Midi1UmpCodec.encodeNoteOnWord(
                    channel: ControllerMidiMapping.channel,
                    note: note,
                    velocity: 0
                )
            )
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

        let word = Midi1UmpCodec.encodeNoteOnWord(
            channel: ControllerMidiMapping.channel,
            note: note,
            velocity: 127
        )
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
            self?.sendCurrentControls()
        }
        timer.resume()
        streamTimer = timer
        onLog?("Started continuous MIDI stream at \(rate.label)")
    }

    private func sendCurrentControls() {
        let controls = state.withLock { $0.latestControls }
        let words = [
            Midi1UmpCodec.encodePitchBendWord(
                channel: ControllerMidiMapping.channel,
                normalized: controls.steering
            ),
            Midi1UmpCodec.encodeControlChangeWord(
                channel: ControllerMidiMapping.channel,
                controller: ControllerMidiMapping.throttleCC,
                value: ControllerMidiMapping.controlValue7Bit(controls.throttle)
            ),
            Midi1UmpCodec.encodeControlChangeWord(
                channel: ControllerMidiMapping.channel,
                controller: ControllerMidiMapping.brakeCC,
                value: ControllerMidiMapping.controlValue7Bit(controls.brake)
            ),
        ]
        _ = sendWords(words)
    }

    @discardableResult
    private func sendWord(_ word: UInt32) -> Bool {
        sendWords([word])
    }

    @discardableResult
    private func sendWords(_ words: [UInt32]) -> Bool {
        let dest = state.withLock { $0.selectedDestination }
        guard dest != 0, outputPort != 0, !words.isEmpty else { return false }

        var list = MIDIEventList()
        var pkt = MIDIEventListInit(&list, ._1_0)
        for word in words {
            var mutableWord = word
            pkt = withUnsafePointer(to: &mutableWord) { ptr in
                MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, pkt, 0, 1, ptr)
            }
        }

        let status = MIDISendEventList(outputPort, dest, &list)
        if status == noErr {
            let total = state.withLock { s -> UInt64 in
                s.sentPacketCount += UInt64(words.count)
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

    private func handleNotification(_ notificationPtr: UnsafePointer<MIDINotification>) {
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
                let name = ptr.pointee.propertyName.takeUnretainedValue() as String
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
