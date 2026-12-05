import CoreMIDI
import Dispatch
import Foundation
import MidiReceiverCore
import os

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

private func endpointDescription(_ endpoint: MIDIEndpointRef) -> String {
    let name = midiStringProperty(endpoint, property: kMIDIPropertyDisplayName)
        ?? midiStringProperty(endpoint, property: kMIDIPropertyName)
        ?? "Unknown Endpoint"
    let driver = midiStringProperty(endpoint, property: kMIDIPropertyDriverOwner)
    let uniqueId = midiIntProperty(endpoint, property: kMIDIPropertyUniqueID)
    let isOffline = (midiIntProperty(endpoint, property: kMIDIPropertyOffline) ?? 0) != 0

    var parts = ["\"\(name)\""]
    if let uniqueId { parts.append("id=\(uniqueId)") }
    if let driver { parts.append("driver=\(driver)") }
    if isOffline { parts.append("offline") }
    return parts.joined(separator: " ")
}

private struct ConnectedSource: Sendable {
    let endpoint: MIDIEndpointRef
    let name: String
}

private struct ReceiverState: Sendable {
    var connectedSources: [MIDIEndpointRef: ConnectedSource] = [:]
    var tracker: PacketRateTracker
    var lastRateReportNs: UInt64
    var silenceTriggered = false
}

final class MidiReceiverService: @unchecked Sendable {
    private let startNs = monotonicNs()
    private let state: OSAllocatedUnfairLock<ReceiverState>
    private let echoEnabled: Bool
    private let summaryOnly: Bool

    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var outputPort = MIDIPortRef()
    private var virtualDestination = MIDIEndpointRef()
    private var timer: DispatchSourceTimer?

    init(echoEnabled: Bool, summaryOnly: Bool) {
        self.echoEnabled = echoEnabled
        self.summaryOnly = summaryOnly
        let nowNs = monotonicNs()
        self.state = OSAllocatedUnfairLock(
            initialState: ReceiverState(
                tracker: PacketRateTracker(startNs: nowNs),
                lastRateReportNs: nowNs
            )
        )
    }

    func elapsedMs(atNs nowNs: UInt64 = monotonicNs()) -> Double {
        Double(nowNs &- startNs) / 1_000_000.0
    }

    func start(createVirtualDestination: Bool = true) throws {
        let clientStatus = MIDIClientCreateWithBlock("PhoneControllerMacPoC" as CFString, &client) {
            [weak self] notificationPtr in
            self?.handleNotification(notificationPtr)
        }
        guard clientStatus == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(clientStatus))
        }

        let inputStatus = MIDIInputPortCreateWithProtocol(
            client,
            "PhoneControllerInput" as CFString,
            ._1_0,
            &inputPort
        ) { [weak self] eventListPtr, srcConnRefCon in
            let sourceEndpoint = srcConnRefCon.map {
                MIDIEndpointRef(UInt(bitPattern: $0))
            } ?? 0
            self?.handleEventList(eventListPtr, fromExternalSource: sourceEndpoint)
        }
        guard inputStatus == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(inputStatus))
        }

        let outputStatus = MIDIOutputPortCreate(client, "PhoneControllerOutput" as CFString, &outputPort)
        guard outputStatus == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(outputStatus))
        }

        if createVirtualDestination {
            let destStatus = MIDIDestinationCreateWithProtocol(
                client,
                "PhoneController PoC In" as CFString,
                ._1_0,
                &virtualDestination
            ) { [weak self] eventListPtr, _ in
                self?.handleEventList(eventListPtr, fromExternalSource: 0)
            }
            if destStatus == noErr {
                log("Created virtual MIDI destination: \"PhoneController PoC In\"")
            } else {
                log("Warning: failed to create virtual destination (OSStatus \(destStatus))")
            }
        }

        syncSources(reason: "startup")
        listDestinations()
        startWatchdogTimer()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        if virtualDestination != 0 {
            MIDIEndpointDispose(virtualDestination)
            virtualDestination = 0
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

    private func log(_ message: String) {
        let ts = String(format: "%10.3f ms", elapsedMs())
        print("[\(ts)] \(message)")
        fflush(stdout)
    }

    private func startWatchdogTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))

        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let nowNs = monotonicNs()
            let (triggerWatchdog, rateToPrint) = self.state.withLock { s -> (Bool, RateSnapshot?) in
                var trigger = false
                var snapshotToReturn: RateSnapshot?

                if let silence = s.tracker.silenceMs(atNs: nowNs), silence > 250.0, !s.silenceTriggered {
                    s.silenceTriggered = true
                    trigger = true
                }
                if Double(nowNs &- s.lastRateReportNs) >= 1_000_000_000.0 {
                    let snapshot = s.tracker.snapshotAndResetWindow(atNs: nowNs)
                    s.lastRateReportNs = nowNs
                    if snapshot.windowPackets > 0 {
                        snapshotToReturn = snapshot
                    }
                }
                return (trigger, snapshotToReturn)
            }

            if triggerWatchdog {
                self.log("[WATCHDOG] No MIDI packets for >250 ms (failsafe would release held keys)")
            }
            if let r = rateToPrint {
                let gapText: String
                if let minG = r.minGapMs, let avgG = r.avgGapMs, let maxG = r.maxGapMs {
                    gapText = String(format: "gap min=%.2f avg=%.2f max=%.2f ms", minG, avgG, maxG)
                } else {
                    gapText = "gap n/a"
                }
                self.log(String(
                    format: "[RATE] %.1f Hz (%llu pkts/s, total=%llu) | %@",
                    r.rateHz,
                    r.windowPackets,
                    r.totalPackets,
                    gapText
                ))
            }
        }
        timer.resume()
        self.timer = timer
    }

    private func handleNotification(
        _ notificationPtr: UnsafePointer<MIDINotification>
    ) {
        switch notificationPtr.pointee.messageID {
        case .msgObjectAdded:
            notificationPtr.withMemoryRebound(
                to: MIDIObjectAddRemoveNotification.self,
                capacity: 1
            ) { ptr in
                let event = ptr.pointee
                if event.childType == .source {
                    log("MIDI source ADDED: \(endpointDescription(event.child))")
                } else if event.childType == .destination {
                    log("MIDI destination ADDED: \(endpointDescription(event.child))")
                }
            }
            syncSources(reason: "objectAdded")

        case .msgObjectRemoved:
            notificationPtr.withMemoryRebound(
                to: MIDIObjectAddRemoveNotification.self,
                capacity: 1
            ) { ptr in
                let event = ptr.pointee
                if event.childType == .source {
                    let removed = state.withLock {
                        $0.connectedSources.removeValue(forKey: event.child)
                    }
                    if let removed {
                        log("MIDI source REMOVED (unplugged/offline): \"\(removed.name)\"")
                    } else {
                        log("MIDI source REMOVED: endpoint=\(event.child)")
                    }
                } else if event.childType == .destination {
                    log("MIDI destination REMOVED: \(endpointDescription(event.child))")
                }
            }
            syncSources(reason: "objectRemoved")

        case .msgSetupChanged:
            log("MIDI setup changed")
            syncSources(reason: "setupChanged")

        case .msgPropertyChanged:
            notificationPtr.withMemoryRebound(
                to: MIDIObjectPropertyChangeNotification.self,
                capacity: 1
            ) { ptr in
                let event = ptr.pointee
                let propertyName = event.propertyName.takeUnretainedValue() as String
                if propertyName == (kMIDIPropertyOffline as String) {
                    log("MIDI property changed (\(propertyName)): \(endpointDescription(event.object))")
                    syncSources(reason: "offlineChanged")
                }
            }

        default:
            break
        }
    }

    private func syncSources(reason: String) {
        let count = MIDIGetNumberOfSources()
        var activeEndpoints = Set<MIDIEndpointRef>()

        for index in 0..<count {
            let source = MIDIGetSource(index)
            guard source != 0 else { continue }
            activeEndpoints.insert(source)

            let alreadyConnected = state.withLock { $0.connectedSources[source] != nil }
            if !alreadyConnected {
                let connRefCon = UnsafeMutableRawPointer(bitPattern: UInt(source))
                let status = MIDIPortConnectSource(inputPort, source, connRefCon)
                let desc = endpointDescription(source)
                if status == noErr {
                    let name = midiStringProperty(source, property: kMIDIPropertyDisplayName)
                        ?? midiStringProperty(source, property: kMIDIPropertyName)
                        ?? "Source \(index)"
                    state.withLock {
                        $0.connectedSources[source] = ConnectedSource(endpoint: source, name: name)
                    }
                    log("Connected to MIDI source [\(reason)]: \(desc)")
                } else {
                    log("Failed to connect MIDI source \(desc): OSStatus \(status)")
                }
            }
        }

        let activeEndpointsSnapshot = activeEndpoints
        let stale = state.withLock { s -> [MIDIEndpointRef] in
            let removed = s.connectedSources.keys.filter { !activeEndpointsSnapshot.contains($0) }
            for key in removed {
                s.connectedSources.removeValue(forKey: key)
            }
            return removed
        }
        for ep in stale {
            MIDIPortDisconnectSource(inputPort, ep)
        }

        if count == 0 && reason == "startup" {
            log("No external MIDI sources found yet. Plug in iPhone & enable it in Audio MIDI Setup (MIDI Studio).")
        }
    }

    private func listDestinations() {
        let count = MIDIGetNumberOfDestinations()
        if count == 0 {
            log("External MIDI destinations: none")
            return
        }
        for index in 0..<count {
            let dest = MIDIGetDestination(index)
            if dest != 0, dest != virtualDestination {
                log("Available MIDI destination [\(index)]: \(endpointDescription(dest))")
            }
        }
    }

    private func handleEventList(
        _ eventListPtr: UnsafePointer<MIDIEventList>,
        fromExternalSource sourceEndpoint: MIDIEndpointRef
    ) {
        let sourceLabel: String = if sourceEndpoint == 0 {
            "virtual-in"
        } else {
            state.withLock { $0.connectedSources[sourceEndpoint]?.name ?? "src-\\(sourceEndpoint)" }
        }

        for packet in eventListPtr.unsafeSequence() {
            let words = MIDIEventPacket.WordCollection(packet)

            for word in words {
                let nowNs = monotonicNs()
                let gapMs = state.withLock { s -> Double? in
                    s.silenceTriggered = false
                    return s.tracker.recordPacket(atNs: nowNs)
                }

                if let event = Midi1UmpCodec.decodeWord(word) {
                    let shouldPrint: Bool

                    switch event {
                    case .noteOn, .noteOff:
                        shouldPrint = true
                    case .controlChange, .pitchBend:
                        shouldPrint = !summaryOnly
                    }

                    if shouldPrint {
                        let gapStr = gapMs.map {
                            String(format: " (+%.2f ms)", $0)
                        } ?? ""

                        log("[\(sourceLabel)] \(event.summary)\(gapStr)")
                    }

                    if echoEnabled && sourceEndpoint != 0 {
                        if case .noteOn = event {
                            echoWordToMatchingDestinations(
                                word,
                                sourceName: sourceLabel
                            )
                        }
                    }
                } else if !summaryOnly {
                    log("[\(sourceLabel)] UMP raw: 0x\(String(format: "%08X", word))")
                }
            }
        }
    }

    private func echoWordToMatchingDestinations(_ word: UInt32, sourceName: String) {
        var eventList = MIDIEventList()
        let packet = MIDIEventListInit(&eventList, ._1_0)
        var mutableWord = word
        _ = withUnsafePointer(to: &mutableWord) { wordPtr in
            MIDIEventListAdd(&eventList, MemoryLayout<MIDIEventList>.size, packet, 0, 1, wordPtr)
        }

        let count = MIDIGetNumberOfDestinations()
        for index in 0..<count {
            let dest = MIDIGetDestination(index)
            guard dest != 0, dest != virtualDestination else { continue }
            let destName = midiStringProperty(dest, property: kMIDIPropertyDisplayName)
                ?? midiStringProperty(dest, property: kMIDIPropertyName)
                ?? ""
            if destName == sourceName || destName.localizedCaseInsensitiveContains("iPhone") {
                MIDISendEventList(outputPort, dest, &eventList)
            }
        }
    }
}

func runSelfTest() throws {
    let receiver = MidiReceiverService(echoEnabled: false, summaryOnly: false)
    try receiver.start(createVirtualDestination: true)

    var testClient = MIDIClientRef()
    var testOutPort = MIDIPortRef()
    guard MIDIClientCreate("SelfTestSender" as CFString, nil, nil, &testClient) == noErr,
          MIDIOutputPortCreate(testClient, "SelfTestOut" as CFString, &testOutPort) == noErr
    else {
        throw NSError(domain: "SelfTest", code: 1)
    }

    defer {
        MIDIPortDispose(testOutPort)
        MIDIClientDispose(testClient)
        receiver.stop()
    }

    // Locate our virtual destination in CoreMIDI's destination list
    var targetDest: MIDIEndpointRef = 0
    for i in 0..<MIDIGetNumberOfDestinations() {
        let dest = MIDIGetDestination(i)
        if midiStringProperty(dest, property: kMIDIPropertyName) == "PhoneController PoC In" {
            targetDest = dest
            break
        }
    }
    guard targetDest != 0 else {
        throw NSError(domain: "SelfTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Virtual destination not found"])
    }

    func sendWord(_ word: UInt32) {
        var list = MIDIEventList()
        let pkt = MIDIEventListInit(&list, ._1_0)
        var w = word
        _ = withUnsafePointer(to: &w) { ptr in
            MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, pkt, 0, 1, ptr)
        }
        MIDISendEventList(testOutPort, targetDest, &list)
    }

    print("Running CoreMIDI self-test burst (~60 Hz for 0.5s)...")
    sendWord(Midi1UmpCodec.encodeNoteOnWord(note: 60, velocity: 127))
    for i in 0..<30 {
        let steer = -1.0 + (2.0 * Double(i) / 29.0)
        sendWord(Midi1UmpCodec.encodePitchBendWord(normalized: steer))
        Thread.sleep(forTimeInterval: 1.0 / 60.0)
    }
    sendWord(Midi1UmpCodec.encodeNoteOnWord(note: 60, velocity: 0))
    Thread.sleep(forTimeInterval: 0.35)
    print("Self-test completed.")
}

let args = Set(CommandLine.arguments.dropFirst())

if args.contains("--help") || args.contains("-h") {
    print("""
    mac-midi-receiver — CoreMIDI wired USB PoC receiver

    Usage:
      swift run mac-midi-receiver [options]

    Options:
      --summary-only   Only print connection events, notes, watchdog alerts, and 1 Hz rate stats
      --no-echo        Do not echo incoming NoteOn packets back to matching MIDI destinations
      --self-test      Send a synthetic 60 Hz MIDI burst through CoreMIDI and exit
      -h, --help       Show this help
    """)
    exit(0)
}

if args.contains("--self-test") {
    try runSelfTest()
    exit(0)
}

let receiver = MidiReceiverService(
    echoEnabled: !args.contains("--no-echo"),
    summaryOnly: args.contains("--summary-only")
)
try receiver.start(createVirtualDestination: true)

signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)

let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
let shutdown: () -> Void = {
    print("\nStopping mac-midi-receiver...")
    receiver.stop()
    CFRunLoopStop(CFRunLoopGetMain())
}
sigInt.setEventHandler(handler: shutdown)
sigTerm.setEventHandler(handler: shutdown)
sigInt.resume()
sigTerm.resume()

print("Listening for CoreMIDI events (Ctrl+C to quit)...")
CFRunLoopRun()
