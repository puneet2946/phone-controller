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
}
