import CoreMIDI
import Dispatch
import Foundation
import MidiReceiverCore

private let channel: UInt8 = 0
private let throttleCC: UInt8 = 20
private let brakeCC: UInt8 = 21

private let actionNotes: [String: UInt8] = [
    "gearUp": 60,
    "gearDown": 61,
    "drs": 62,
    "pause": 63
]

private var midiClient = MIDIClientRef()
private var virtualSource = MIDIEndpointRef()
private var lastControlsAt: Date?
private var watchdogTask: Task<Void, Never>?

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
    let clamped = max(0.0, min(1.0, value))
    let midiValue = UInt8((clamped * 127.0).rounded())

    sendWord(
        Midi1UmpCodec.encodeControlChangeWord(
            channel: channel,
            controller: controller,
            value: midiValue
        )
    )
}

@MainActor
private func releaseAll() {
    sendWord(
        Midi1UmpCodec.encodePitchBendWord(
            channel: channel,
            normalized: 0.0
        )
    )

    sendControlChange(controller: throttleCC, value: 0.0)
    sendControlChange(controller: brakeCC, value: 0.0)
}

@MainActor
private func handleControls(_ command: [String: Any]) {
    guard
        let steering = command["steering"] as? Double,
        let throttle = command["throttle"] as? Double,
        let brake = command["brake"] as? Double,
        steering.isFinite,
        throttle.isFinite,
        brake.isFinite,
        (-1.0...1.0).contains(steering),
        (0.0...1.0).contains(throttle),
        (0.0...1.0).contains(brake)
    else {
        fputs("Rejected invalid controls command\n", stderr)
        return
    }

    lastControlsAt = Date()

    sendWord(
        Midi1UmpCodec.encodePitchBendWord(
            channel: channel,
            normalized: steering
        )
    )

    sendControlChange(controller: throttleCC, value: throttle)
    sendControlChange(controller: brakeCC, value: brake)
}

@MainActor
private func handleAction(_ command: [String: Any]) {
    guard
        let action = command["action"] as? String,
        let note = actionNotes[action]
    else {
        fputs("Rejected unknown MIDI action\n", stderr)
        return
    }

    sendWord(
        Midi1UmpCodec.encodeNoteOnWord(
            channel: channel,
            note: note,
            velocity: 100
        )
    )

    Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(80))

        sendWord(
            Midi1UmpCodec.encodeNoteOnWord(
                channel: channel,
                note: note,
                velocity: 0
            )
        )
    }
}

@MainActor
private func watchdogTick() {
    guard let previousControlsAt = lastControlsAt else { return }

    if Date().timeIntervalSince(previousControlsAt) > 0.250 {
        lastControlsAt = nil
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

            if Task.isCancelled {
                break
            }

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
    guard let data = line.data(using: .utf8) else {
        return
    }

    do {
        guard
            let command = try JSONSerialization.jsonObject(with: data)
                as? [String: Any],
            let type = command["type"] as? String
        else {
            fputs("Rejected invalid JSON command\n", stderr)
            return
        }

        switch type {
        case "controls":
            handleControls(command)

        case "action":
            handleAction(command)

        case "releaseAll":
            lastControlsAt = nil
            releaseAll()

        default:
            fputs("Unknown command type: \(type)\n", stderr)
        }
    } catch {
        fputs("Invalid JSON command: \(error)\n", stderr)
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
