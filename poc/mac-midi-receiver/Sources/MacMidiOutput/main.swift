import CoreMIDI
import Dispatch
import Foundation
import MidiReceiverCore

private enum BridgeCommand: Decodable {
    case controls(steering: Double, throttle: Double, brake: Double)
    case action(ControllerAction)
    case releaseAll

    private enum CodingKeys: String, CodingKey {
        case type
        case steering
        case throttle
        case brake
        case action
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)

        switch type {
        case "controls":
            self = .controls(
                steering: try container.decode(Double.self, forKey: .steering),
                throttle: try container.decode(Double.self, forKey: .throttle),
                brake: try container.decode(Double.self, forKey: .brake)
            )
        case "action":
            self = .action(try container.decode(ControllerAction.self, forKey: .action))
        case "releaseAll":
            self = .releaseAll
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown command type: \(type)"
            )
        }
    }
}

private var midiClient = MIDIClientRef()
private var virtualSource = MIDIEndpointRef()
private var lastControlsNs: UInt64?
private var watchdogTask: Task<Void, Never>?
private let jsonDecoder = JSONDecoder()

private func monotonicNs() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}

@MainActor
private func sendWord(_ word: UInt32) {
    guard virtualSource != 0 else { return }

    var eventList = MIDIEventList()
    let packet = MIDIEventListInit(&eventList, ._1_0)
    var mutableWord = word

    withUnsafePointer(to: &mutableWord) { wordPointer in
        _ = MIDIEventListAdd(
            &eventList,
            MemoryLayout<MIDIEventList>.size,
            packet,
            0,
            1,
            wordPointer
        )
    }

    let status = MIDIReceivedEventList(virtualSource, &eventList)
    if status != noErr {
        fputs("MIDI output error: \(status)\n", stderr)
    }
}

@MainActor
private func sendControlChange(controller: UInt8, value: Double) {
    sendWord(
        Midi1UmpCodec.encodeControlChangeWord(
            channel: ControllerMidiMapping.channel,
            controller: controller,
            value: ControllerMidiMapping.controlValue7Bit(value)
        )
    )
}

@MainActor
private func releaseAll() {
    sendWord(
        Midi1UmpCodec.encodePitchBendWord(
            channel: ControllerMidiMapping.channel,
            normalized: 0.0
        )
    )
    sendControlChange(controller: ControllerMidiMapping.throttleCC, value: 0.0)
    sendControlChange(controller: ControllerMidiMapping.brakeCC, value: 0.0)
}

@MainActor
private func handleControls(steering: Double, throttle: Double, brake: Double) {
    guard steering.isFinite,
          throttle.isFinite,
          brake.isFinite,
          (-1.0...1.0).contains(steering),
          (0.0...1.0).contains(throttle),
          (0.0...1.0).contains(brake)
    else {
        fputs("Rejected invalid controls command\n", stderr)
        return
    }

    lastControlsNs = monotonicNs()

    sendWord(
        Midi1UmpCodec.encodePitchBendWord(
            channel: ControllerMidiMapping.channel,
            normalized: steering
        )
    )
    sendControlChange(controller: ControllerMidiMapping.throttleCC, value: throttle)
    sendControlChange(controller: ControllerMidiMapping.brakeCC, value: brake)
}

@MainActor
private func handleAction(_ action: ControllerAction) {
    let note = ControllerMidiMapping.note(for: action)

    sendWord(
        Midi1UmpCodec.encodeNoteOnWord(
            channel: ControllerMidiMapping.channel,
            note: note,
            velocity: 100
        )
    )

    Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(80))
        sendWord(
            Midi1UmpCodec.encodeNoteOnWord(
                channel: ControllerMidiMapping.channel,
                note: note,
                velocity: 0
            )
        )
    }
}

@MainActor
private func watchdogTick() {
    guard let previousControlsNs = lastControlsNs else { return }

    let elapsedMs = Double(monotonicNs() - previousControlsNs) / 1_000_000.0
    if elapsedMs > 250.0 {
        lastControlsNs = nil
        releaseAll()
        print("{\"type\":\"failsafe\"}")
        fflush(stdout)
    }
}

@MainActor
private func startWatchdog() {
    watchdogTask = Task { @MainActor in
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { break }
            watchdogTick()
        }
    }
}

@MainActor
private func shutdown() {
    watchdogTask?.cancel()
    watchdogTask = nil
    releaseAll()

    if virtualSource != 0 {
        MIDIEndpointDispose(virtualSource)
        virtualSource = 0
    }
    if midiClient != 0 {
        MIDIClientDispose(midiClient)
        midiClient = 0
    }
}

@MainActor
private func processLine(_ line: String) {
    guard let data = line.data(using: .utf8) else { return }

    do {
        let command = try jsonDecoder.decode(BridgeCommand.self, from: data)
        switch command {
        case let .controls(steering, throttle, brake):
            handleControls(steering: steering, throttle: throttle, brake: brake)
        case let .action(action):
            handleAction(action)
        case .releaseAll:
            lastControlsNs = nil
            releaseAll()
        }
    } catch {
        fputs("Rejected invalid JSON command: \(error)\n", stderr)
    }
}

@MainActor
private func run() {
    let clientStatus = MIDIClientCreate(
        "PhoneController MIDI Output" as CFString,
        nil,
        nil,
        &midiClient
    )
    guard clientStatus == noErr else {
        fputs("Failed to create MIDI client: \(clientStatus)\n", stderr)
        exit(1)
    }

    let sourceStatus = MIDISourceCreateWithProtocol(
        midiClient,
        "PhoneController" as CFString,
        ._1_0,
        &virtualSource
    )
    guard sourceStatus == noErr else {
        fputs("Failed to create virtual MIDI source: \(sourceStatus)\n", stderr)
        MIDIClientDispose(midiClient)
        exit(1)
    }

    startWatchdog()
    print("{\"type\":\"ready\",\"source\":\"PhoneController\"}")
    fflush(stdout)

    Task { @MainActor in
        do {
            for try await line in FileHandle.standardInput.bytes.lines {
                processLine(line)
            }
        } catch {
            fputs("Standard input error: \(error)\n", stderr)
        }

        shutdown()
        exit(0)
    }
}

Task { @MainActor in
    run()
}

dispatchMain()
