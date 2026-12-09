import Foundation
import Testing
@testable import MidiReceiverCore

@Suite("MidiReceiverCore Tests")
struct MidiReceiverCoreTests {
    @Test("Pitch bend round-trips center and extremes")
    func pitchBendRoundTrip() {
        let centerWord = Midi1UmpCodec.encodePitchBendWord(normalized: 0.0)
        #expect(
            Midi1UmpCodec.decodeWord(centerWord)
                == .pitchBend(channel: 0, raw14: 8_192, normalized: 0.0)
        )

        let leftWord = Midi1UmpCodec.encodePitchBendWord(normalized: -1.0)
        #expect(
            Midi1UmpCodec.decodeWord(leftWord)
                == .pitchBend(channel: 0, raw14: 0, normalized: -1.0)
        )

        let rightWord = Midi1UmpCodec.encodePitchBendWord(normalized: 1.0)
        #expect(
            Midi1UmpCodec.decodeWord(rightWord)
                == .pitchBend(channel: 0, raw14: 16_383, normalized: 1.0)
        )
    }

    @Test("Note On with velocity 0 decodes as Note Off")
    func noteOnZeroVelocity() {
        let word = Midi1UmpCodec.encodeNoteOnWord(channel: 2, note: 64, velocity: 0)
        #expect(
            Midi1UmpCodec.decodeWord(word)
                == .noteOff(channel: 2, note: 64, velocity: 0)
        )
    }

    @Test("Control Change decodes channel, controller, and value")
    func controlChangeDecode() {
        let word = Midi1UmpCodec.encodeControlChangeWord(channel: 1, controller: 7, value: 100)
        #expect(
            Midi1UmpCodec.decodeWord(word)
                == .controlChange(channel: 1, controller: 7, value: 100)
        )
    }

    @Test("Non-channel-voice UMP word returns nil")
    func nonChannelVoiceReturnsNil() {
        let sysExHeaderWord: UInt32 = 0x3000_0000
        #expect(Midi1UmpCodec.decodeWord(sysExHeaderWord) == nil)
    }

    @Test("PacketRateTracker measures rate, gaps, and silence")
    func packetRateTracker() {
        var tracker = PacketRateTracker(startNs: 0)
        #expect(tracker.recordPacket(atNs: 10_000_000) == nil)
        let gap1 = tracker.recordPacket(atNs: 26_000_000)
        let gap2 = tracker.recordPacket(atNs: 44_000_000)

        #expect(abs((gap1 ?? -1) - 16.0) < 0.001)
        #expect(abs((gap2 ?? -1) - 18.0) < 0.001)
        #expect(abs((tracker.silenceMs(atNs: 300_000_000) ?? -1) - 256.0) < 0.001)

        let snapshot = tracker.snapshotAndResetWindow(atNs: 1_000_000_000)
        #expect(snapshot.totalPackets == 3)
        #expect(snapshot.windowPackets == 3)
        #expect(abs(snapshot.rateHz - 3.0) < 0.01)
        #expect(abs((snapshot.minGapMs ?? -1) - 16.0) < 0.001)
        #expect(abs((snapshot.avgGapMs ?? -1) - 17.0) < 0.001)
        #expect(abs((snapshot.maxGapMs ?? -1) - 18.0) < 0.001)
    }

    @Test("ControlsSnapshot clamps out-of-range and non-finite inputs")
    func controlsSnapshotClamping() {
        let clamped = ControlsSnapshot(steering: 1.8, throttle: -0.5, brake: .nan)
        #expect(clamped.steering == 1.0)
        #expect(clamped.throttle == 0.0)
        #expect(clamped.brake == 0.0)
        #expect(clamped.isValid)
    }

    @Test("Wire messages encode and decode cleanly")
    func wireProtocolCoding() throws {
        let encodedControls = try JSONEncoder().encode(
            ClientWireMessage.controls(
                sequence: 42,
                state: ControlsSnapshot(steering: -0.25, throttle: 0.8, brake: 0.0)
            )
        )
        let rawObj = try JSONSerialization.jsonObject(with: encodedControls) as? [String: Any]
        #expect(rawObj?["type"] as? String == "controls")
        #expect(rawObj?["sequence"] as? Int == 42)

        let serverJSON = Data(#"{"type":"pairResult","accepted":true,"sessionToken":"abc123"}"#.utf8)
        let decoded = try JSONDecoder().decode(ServerWireMessage.self, from: serverJSON)
        #expect(decoded == .pairResult(accepted: true, sessionToken: "abc123", reason: nil))
    }

    @Test("TiltSteeringProcessor calibrates baseline, deadzone, and full lock")
    func tiltSteeringProcessor() {
        var processor = TiltSteeringProcessor(
            config: TiltSteeringConfig(
                deadzoneRadians: 0.02,
                fullLockRadians: 0.30,
                smoothingAlpha: 1.0
            )
        )

        // First sample captures baseline and outputs 0.
        #expect(processor.process(pitchRadians: 0.10) == 0.0)
        // Inside deadzone stays 0.
        #expect(processor.process(pitchRadians: 0.115) == 0.0)
        // Beyond deadzone + full lock saturates at +1.0.
        #expect(processor.process(pitchRadians: 0.50) == 1.0)
        // Opposite direction reaches -0.5 at half lock.
        let halfLeft = processor.process(pitchRadians: 0.10 - 0.02 - 0.15)
        #expect(abs(halfLeft - (-0.5)) < 0.001)
    }
}
