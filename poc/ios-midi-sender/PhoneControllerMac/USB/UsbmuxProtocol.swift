import Foundation

nonisolated enum USBTransportConstants {
    static let usbmuxdSocketPath = "/var/run/usbmuxd"
    static let iphoneListenerPort: UInt16 = 47890
    static let localControllerServerHost = "127.0.0.1"
    static let localControllerServerPort: UInt16 = 8080
    static let usbmuxProtocolVersion: UInt32 = 1
    static let usbmuxPlistMessageType: UInt32 = 8
    static let headerByteCount = 16
}

nonisolated struct UsbmuxPacketHeader: Equatable, Sendable {
    let length: UInt32
    let version: UInt32
    let message: UInt32
    let tag: UInt32

    func encode() -> Data {
        var data = Data(capacity: USBTransportConstants.headerByteCount)
        appendLittleEndian(length, to: &data)
        appendLittleEndian(version, to: &data)
        appendLittleEndian(message, to: &data)
        appendLittleEndian(tag, to: &data)
        return data
    }

    static func decode(from data: Data) -> UsbmuxPacketHeader? {
        guard data.count >= USBTransportConstants.headerByteCount else {
            return nil
        }
        return UsbmuxPacketHeader(
            length: readLittleEndianUInt32(from: data, offset: 0),
            version: readLittleEndianUInt32(from: data, offset: 4),
            message: readLittleEndianUInt32(from: data, offset: 8),
            tag: readLittleEndianUInt32(from: data, offset: 12)
        )
    }

    private func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readLittleEndianUInt32(from data: Data, offset: Int) -> UInt32 {
        let slice = data[data.startIndex + offset ..< data.startIndex + offset + 4]
        var value: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &value) { slice.copyBytes(to: $0) }
        return UInt32(littleEndian: value)
    }
}

nonisolated struct UsbmuxDeviceRecord: Equatable, Identifiable, Sendable {
    let deviceID: Int
    let connectionType: String
    let serialNumber: String?
    let productID: Int?
    let locationID: Int?
    let connectionSpeed: Int64?

    var id: Int { deviceID }

    /// Strictly accept only direct USB connections (`ConnectionType == "USB"`), rejecting `"Network"` or others.
    var isUSB: Bool {
        connectionType == "USB"
    }

    var displayName: String {
        if let serial = serialNumber, !serial.isEmpty {
            let suffix = String(serial.suffix(6))
            return "iPhone USB (\(suffix))"
        }
        return "iPhone USB #\(deviceID)"
    }

    var linkSpeedDescription: String {
        guard let connectionSpeed, connectionSpeed > 0 else {
            return "USB-C"
        }
        if connectionSpeed >= 1_000_000_000 {
            let gbps = Double(connectionSpeed) / 1_000_000_000.0
            return String(format: "%.1f Gbps USB", gbps)
        }
        let mbps = connectionSpeed / 1_000_000
        return "\(mbps) Mbps USB"
    }
}

nonisolated enum UsbmuxResultCode: Int, Equatable, Sendable {
    case ok = 0
    case badCommand = 1
    case badDevice = 2
    case connectionRefused = 3
    case badVersion = 6
    case unknown = -1

    init(rawNumber: Int) {
        self = UsbmuxResultCode(rawValue: rawNumber) ?? .unknown
    }
}

nonisolated enum UsbmuxEvent: Equatable, Sendable {
    case attached(UsbmuxDeviceRecord)
    case detached(deviceID: Int)
    case result(tag: UInt32, number: Int)
    case pairRecord(tag: UInt32, found: Bool)
}

nonisolated enum UsbmuxCodecError: Error, Equatable, Sendable {
    case invalidFrameLength(UInt32)
    case invalidPlistPayload
}

nonisolated enum UsbmuxCodec {
    static func encodeListenPacket(tag: UInt32, programName: String = "PhoneControllerMac") throws -> Data {
        let payload: [String: Any] = [
            "MessageType": "Listen",
            "ClientVersionString": "1.0",
            "ProgName": programName
        ]
        return try frame(plistDictionary: payload, tag: tag)
    }

    /// Encodes a `Connect` request to a USB iPhone port.
    /// Per the usbmuxd plist protocol, `PortNumber` must be encoded in network byte order (`htons(port)`).
    static func encodeConnectPacket(
        deviceID: Int,
        port: UInt16 = USBTransportConstants.iphoneListenerPort,
        tag: UInt32,
        programName: String = "PhoneControllerMac"
    ) throws -> Data {
        let payload: [String: Any] = [
            "MessageType": "Connect",
            "ClientVersionString": "1.0",
            "ProgName": programName,
            "DeviceID": deviceID,
            "PortNumber": Int(port.bigEndian)
        ]
        return try frame(plistDictionary: payload, tag: tag)
    }

    static func encodeReadPairRecordPacket(
        pairRecordID: String,
        tag: UInt32,
        programName: String = "PhoneControllerMac"
    ) throws -> Data {
        let payload: [String: Any] = [
            "MessageType": "ReadPairRecord",
            "ClientVersionString": "1.0",
            "ProgName": programName,
            "PairRecordID": pairRecordID
        ]
        return try frame(plistDictionary: payload, tag: tag)
    }

    static func frame(plistDictionary: [String: Any], tag: UInt32) throws -> Data {
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plistDictionary,
            format: .xml,
            options: 0
        )
        let totalLength = UInt32(USBTransportConstants.headerByteCount + plistData.count)
        let header = UsbmuxPacketHeader(
            length: totalLength,
            version: USBTransportConstants.usbmuxProtocolVersion,
            message: USBTransportConstants.usbmuxPlistMessageType,
            tag: tag
        )
        var frameData = header.encode()
        frameData.append(plistData)
        return frameData
    }

    static func decodeNextFrame(from buffer: inout Data) throws -> (tag: UInt32, payload: [String: Any])? {
        guard buffer.count >= USBTransportConstants.headerByteCount else {
            return nil
        }

        let headerSlice = Data(buffer.prefix(USBTransportConstants.headerByteCount))
        guard let header = UsbmuxPacketHeader.decode(from: headerSlice) else {
            return nil
        }

        let totalLength = Int(header.length)
        guard totalLength >= USBTransportConstants.headerByteCount, totalLength <= 1_048_576 else {
            throw UsbmuxCodecError.invalidFrameLength(header.length)
        }

        guard buffer.count >= totalLength else {
            return nil
        }

        let payloadStart = buffer.startIndex + USBTransportConstants.headerByteCount
        let payloadEnd = buffer.startIndex + totalLength
        let plistData = Data(buffer[payloadStart..<payloadEnd])
        buffer.removeSubrange(buffer.startIndex..<payloadEnd)

        let rawPlist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)
        guard let dict = rawPlist as? [String: Any] else {
            throw UsbmuxCodecError.invalidPlistPayload
        }
        return (header.tag, dict)
    }

    static func parseEvent(payload: [String: Any], tag: UInt32) -> UsbmuxEvent? {
        if payload["PairRecordData"] is Data {
            return .pairRecord(tag: tag, found: true)
        }

        guard let messageType = payload["MessageType"] as? String else {
            return nil
        }

        switch messageType {
        case "Attached":
            guard let properties = payload["Properties"] as? [String: Any],
                  let deviceID = (payload["DeviceID"] as? NSNumber)?.intValue
                    ?? (properties["DeviceID"] as? NSNumber)?.intValue
            else {
                return nil
            }
            let connectionType = (properties["ConnectionType"] as? String) ?? ""
            let serialNumber = (properties["SerialNumber"] as? String)
                ?? (properties["UDID"] as? String)
            let productID = (properties["ProductID"] as? NSNumber)?.intValue
            let locationID = (properties["LocationID"] as? NSNumber)?.intValue
            let connectionSpeed = (properties["ConnectionSpeed"] as? NSNumber)?.int64Value

            return .attached(UsbmuxDeviceRecord(
                deviceID: deviceID,
                connectionType: connectionType,
                serialNumber: serialNumber,
                productID: productID,
                locationID: locationID,
                connectionSpeed: connectionSpeed
            ))

        case "Detached":
            guard let deviceID = (payload["DeviceID"] as? NSNumber)?.intValue else {
                return nil
            }
            return .detached(deviceID: deviceID)

        case "Result":
            let number = (payload["Number"] as? NSNumber)?.intValue ?? -1
            return .result(tag: tag, number: number)

        default:
            return nil
        }
    }
}
