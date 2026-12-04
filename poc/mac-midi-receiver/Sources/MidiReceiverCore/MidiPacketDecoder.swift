import Foundation

/// Decoded MIDI 1.0 Channel Voice events carried inside a Universal MIDI Packet (UMP).
public enum DecodedMidiEvent: Equatable, Sendable {
    case noteOn(channel: UInt8, note: UInt8, velocity: UInt8)
    case noteOff(channel: UInt8, note: UInt8, velocity: UInt8)
    case controlChange(channel: UInt8, controller: UInt8, value: UInt8)
    case pitchBend(channel: UInt8, raw14: UInt16, normalized: Double)

    public var summary: String {
        switch self {
        case let .noteOn(channel, note, velocity):
            return "NoteOn ch=\(channel + 1) note=\(note) vel=\(velocity)"
        case let .noteOff(channel, note, velocity):
            return "NoteOff ch=\(channel + 1) note=\(note) vel=\(velocity)"
        case let .controlChange(channel, controller, value):
            return "CC ch=\(channel + 1) cc=\(controller) val=\(value)"
        case let .pitchBend(channel, raw14, normalized):
            return String(
                format: "PitchBend ch=%d raw14=%u norm=%+.4f",
                channel + 1,
                raw14,
                normalized
            )
        }
    }
}

public enum Midi1UmpCodec {
    /// Converts a 14-bit MIDI Pitch Bend value (0..16383, center 8192) to -1.0...+1.0.
    public static func normalizePitchBend(_ raw14: UInt16) -> Double {
        let clamped = min(raw14, 16_383)
        if clamped <= 8_192 {
            return Double(Int(clamped) - 8_192) / 8_192.0
        }
        return Double(Int(clamped) - 8_192) / 8_191.0
    }

    /// Converts -1.0...+1.0 to a 14-bit MIDI Pitch Bend value (0..16383, center 8192).
    public static func encodePitchBendValue(_ normalized: Double) -> UInt16 {
        let clamped = max(-1.0, min(1.0, normalized))
        if clamped <= 0 {
            return UInt16((8_192.0 + clamped * 8_192.0).rounded())
        }
        return UInt16((8_192.0 + clamped * 8_191.0).rounded())
    }

    /// Decodes a single 32-bit MIDI 1.0 Channel Voice UMP word (message type 0x2).
    public static func decodeWord(_ word: UInt32) -> DecodedMidiEvent? {
        let messageType = UInt8((word >> 28) & 0x0F)
        guard messageType == 0x2 else {
            return nil
        }

        let status = UInt8((word >> 20) & 0x0F)
        let channel = UInt8((word >> 16) & 0x0F)
        let data1 = UInt8((word >> 8) & 0x7F)
        let data2 = UInt8(word & 0x7F)

        switch status {
        case 0x8:
            return .noteOff(channel: channel, note: data1, velocity: data2)
        case 0x9:
            if data2 == 0 {
                return .noteOff(channel: channel, note: data1, velocity: 0)
            }
            return .noteOn(channel: channel, note: data1, velocity: data2)
        case 0xB:
            return .controlChange(channel: channel, controller: data1, value: data2)
        case 0xE:
            let raw14 = UInt16(data1) | (UInt16(data2) << 7)
            return .pitchBend(
                channel: channel,
                raw14: raw14,
                normalized: normalizePitchBend(raw14)
            )
        default:
            return nil
        }
    }

    /// Encodes a Pitch Bend message as a MIDI 1.0 UMP 32-bit word (message type 0x2).
    public static func encodePitchBendWord(
        group: UInt8 = 0,
        channel: UInt8 = 0,
        normalized: Double
    ) -> UInt32 {
        let raw14 = encodePitchBendValue(normalized)
        let lsb = UInt32(raw14 & 0x7F)
        let msb = UInt32((raw14 >> 7) & 0x7F)
        return (0x2 << 28)
            | (UInt32(group & 0x0F) << 24)
            | (0xE << 20)
            | (UInt32(channel & 0x0F) << 16)
            | (lsb << 8)
            | msb
    }

    /// Encodes a Note On message as a MIDI 1.0 UMP 32-bit word (message type 0x2).
    public static func encodeNoteOnWord(
        group: UInt8 = 0,
        channel: UInt8 = 0,
        note: UInt8,
        velocity: UInt8
    ) -> UInt32 {
        return (0x2 << 28)
            | (UInt32(group & 0x0F) << 24)
            | (0x9 << 20)
            | (UInt32(channel & 0x0F) << 16)
            | (UInt32(note & 0x7F) << 8)
            | UInt32(velocity & 0x7F)
    }

    /// Encodes a Control Change message as a MIDI 1.0 UMP 32-bit word (message type 0x2).
    public static func encodeControlChangeWord(
        group: UInt8 = 0,
        channel: UInt8 = 0,
        controller: UInt8,
        value: UInt8
    ) -> UInt32 {
        return (0x2 << 28)
            | (UInt32(group & 0x0F) << 24)
            | (0xB << 20)
            | (UInt32(channel & 0x0F) << 16)
            | (UInt32(controller & 0x7F) << 8)
            | UInt32(value & 0x7F)
    }
}
