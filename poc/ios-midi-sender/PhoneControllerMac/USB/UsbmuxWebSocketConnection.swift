import CryptoKit
import Darwin
import Foundation

nonisolated enum WebSocketTunnelError: LocalizedError, Sendable {
    case handshakeTimeout
    case handshakeInvalidResponse(String)
    case socketWriteFailed(Int32)
    case socketClosed
    case protocolViolation(String)

    var errorDescription: String? {
        switch self {
        case .handshakeTimeout:
            return "Timed out waiting for iPhone WebSocket upgrade."
        case .handshakeInvalidResponse(let detail):
            return "Invalid iPhone WebSocket handshake: \(detail)"
        case .socketWriteFailed(let code):
            return "USB tunnel socket write failed (errno \(code))."
        case .socketClosed:
            return "USB tunnel socket closed."
        case .protocolViolation(let detail):
            return "WebSocket framing error: \(detail)"
        }
    }
}

/// RFC 6455 WebSocket client running directly over a connected POSIX stream descriptor
/// (e.g. a `usbmuxd` Connect Unix socket FD). Thread-safe for full-duplex writes + reader loop.
nonisolated final class UsbmuxWebSocketConnection: UsbmuxConnectedTunnel, @unchecked Sendable {
    private static let websocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    private let fileDescriptor: Int32
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private let pingLock = NSLock()
    private let readQueue: DispatchQueue

    private var readBuffer = Data()
    private var readSource: DispatchSourceRead?
    private var fragmentedOpcode: UInt8?
    private var fragmentedPayload = Data()
    private var pendingPingSentUptimeNs: [Data: UInt64] = [:]
    private var isClosed = false
    private var hasStarted = false

    private var onTextHandler: (@Sendable (String) -> Void)?
    private var onPongRTTHandler: (@Sendable (Double) -> Void)?
    private var onDisconnectHandler: (@Sendable (Error?) -> Void)?

    init(fileDescriptor: Int32, queueLabel: String = "com.phonecontroller.usbmux.websocket") {
        self.fileDescriptor = fileDescriptor
        self.readQueue = DispatchQueue(label: queueLabel, qos: .userInteractive)

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(
            fileDescriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        )
    }

    deinit {
        close(sendCloseFrame: false)
    }

    /// Performs the HTTP/1.1 101 WebSocket client handshake synchronously before enabling DispatchSource reads.
    func performHandshake(hostHeader: String = "127.0.0.1:47890", timeoutSeconds: TimeInterval = 3.0) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            readQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: WebSocketTunnelError.socketClosed)
                    return
                }
                do {
                    try self.performBlockingHandshake(hostHeader: hostHeader, timeoutSeconds: timeoutSeconds)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func start(
        onTextMessage: @escaping @Sendable (String) -> Void,
        onPongRTT: @escaping @Sendable (Double) -> Void,
        onDisconnect: @escaping @Sendable (Error?) -> Void
    ) {
        let shouldStart = stateLock.withLock { () -> Bool in
            guard !isClosed, !hasStarted else {
                return false
            }
            hasStarted = true
            onTextHandler = onTextMessage
            onPongRTTHandler = onPongRTT
            onDisconnectHandler = onDisconnect
            return true
        }
        guard shouldStart else { return }

        // Set non-blocking mode for DispatchSourceRead
        let flags = Darwin.fcntl(fileDescriptor, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: readQueue)
        source.setEventHandler { [weak self] in
            self?.drainAvailableSocketBytes()
        }
        source.setCancelHandler { [weak self] in
            self?.finalizeSocketClose()
        }

        stateLock.withLock {
            readSource = source
        }

        source.resume()

        // Process any trailing WebSocket frame bytes that arrived bundled with the HTTP 101 response.
        readQueue.async { [weak self] in
            self?.parseBufferedFrames()
        }
    }

    func sendText(_ text: String) async throws {
        try writeFrame(opcode: 0x1, payload: Data(text.utf8))
    }

    func sendPing() async throws {
        var nonceValue = UInt64.random(in: UInt64.min...UInt64.max)
        let nonceData = withUnsafeBytes(of: &nonceValue) { Data($0) }
        let nowNs = DispatchTime.now().uptimeNanoseconds

        pingLock.withLock {
            pendingPingSentUptimeNs[nonceData] = nowNs
            if pendingPingSentUptimeNs.count > 16 {
                pendingPingSentUptimeNs.removeAll()
                pendingPingSentUptimeNs[nonceData] = nowNs
            }
        }

        try writeFrame(opcode: 0x9, payload: nonceData)
    }

    func close() {
        close(sendCloseFrame: true)
    }

    func close(sendCloseFrame: Bool) {
        let teardown: (source: DispatchSourceRead?, handler: (@Sendable (Error?) -> Void)?)? = stateLock.withLock {
            guard !isClosed else { return nil }
            isClosed = true
            let source = readSource
            readSource = nil
            let disconnectHandler = onDisconnectHandler
            onDisconnectHandler = nil
            onTextHandler = nil
            onPongRTTHandler = nil
            return (source, disconnectHandler)
        }
        guard let teardown else { return }

        if sendCloseFrame {
            try? writeFrameUnchecked(opcode: 0x8, payload: Data([0x03, 0xE8]))
        }

        if let source = teardown.source {
            source.cancel()
        } else {
            finalizeSocketClose()
        }

        teardown.handler?(nil)
    }

    // MARK: - Handshake Internals

    private func performBlockingHandshake(hostHeader: String, timeoutSeconds: TimeInterval) throws {
        let key = randomBase64Key(byteCount: 16)
        let expectedAccept = expectedSecWebSocketAccept(for: key)

        let request = [
            "GET / HTTP/1.1",
            "Host: \(hostHeader)",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: \(key)",
            "Sec-WebSocket-Version: 13",
            "",
            ""
        ].joined(separator: "\r\n")

        try writeRawBytes(Data(request.utf8))

        let delimiter = Data("\r\n\r\n".utf8)
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var handshakeBuffer = Data()
        var scratch = [UInt8](repeating: 0, count: 4096)

        while handshakeBuffer.range(of: delimiter) == nil {
            let remainingMs = Int32(max(1.0, deadline.timeIntervalSinceNow * 1000.0))
            if deadline.timeIntervalSinceNow <= 0 {
                throw WebSocketTunnelError.handshakeTimeout
            }

            var pollFd = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pollFd, 1, remainingMs)
            if ready == 0 {
                throw WebSocketTunnelError.handshakeTimeout
            }
            if ready < 0 {
                if errno == EINTR { continue }
                throw WebSocketTunnelError.handshakeInvalidResponse("poll failed (\(errno))")
            }

            let count = Darwin.recv(fileDescriptor, &scratch, scratch.count, 0)
            if count == 0 {
                throw WebSocketTunnelError.socketClosed
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw WebSocketTunnelError.handshakeInvalidResponse("recv failed (\(errno))")
            }

            handshakeBuffer.append(contentsOf: scratch[..<count])
            if handshakeBuffer.count > 16_384 {
                throw WebSocketTunnelError.handshakeInvalidResponse("HTTP upgrade header exceeded 16 KB")
            }
        }

        guard let headerEndRange = handshakeBuffer.range(of: delimiter) else {
            throw WebSocketTunnelError.handshakeTimeout
        }

        let headerData = Data(handshakeBuffer[..<headerEndRange.lowerBound])
        let trailingData = Data(handshakeBuffer[headerEndRange.upperBound...])
        if !trailingData.isEmpty {
            readBuffer.append(trailingData)
        }

        guard let headerString = String(data: headerData, encoding: .utf8) else {
            throw WebSocketTunnelError.handshakeInvalidResponse("Response was not valid UTF-8")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let statusLine = lines.first, statusLine.contains("101") else {
            throw WebSocketTunnelError.handshakeInvalidResponse(lines.first ?? "Empty HTTP response")
        }

        var acceptValue: String?
        for line in lines.dropFirst() {
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let name = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            if name == "sec-websocket-accept" {
                acceptValue = value
                break
            }
        }

        guard acceptValue == expectedAccept else {
            throw WebSocketTunnelError.handshakeInvalidResponse("Sec-WebSocket-Accept mismatch")
        }
    }

    private func randomBase64Key(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255)
        }
        return Data(bytes).base64EncodedString()
    }

    private func expectedSecWebSocketAccept(for key: String) -> String {
        let combined = Data((key + Self.websocketGUID).utf8)
        let digest = Insecure.SHA1.hash(data: combined)
        return Data(digest).base64EncodedString()
    }

    // MARK: - Frame Read / Write

    private func drainAvailableSocketBytes() {
        var scratch = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = Darwin.recv(fileDescriptor, &scratch, scratch.count, 0)
            if bytesRead > 0 {
                readBuffer.append(contentsOf: scratch[..<bytesRead])
                parseBufferedFrames()
            } else if bytesRead == 0 {
                finishWithDisconnect(nil)
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                if errno == EINTR {
                    continue
                }
                finishWithDisconnect(WebSocketTunnelError.socketClosed)
                return
            }
        }
    }

    private func parseBufferedFrames() {
        while true {
            guard readBuffer.count >= 2 else { return }

            let b0 = readBuffer[readBuffer.startIndex]
            let b1 = readBuffer[readBuffer.startIndex + 1]
            let isFinal = (b0 & 0x80) != 0
            let opcode = b0 & 0x0F
            let isMasked = (b1 & 0x80) != 0
            var payloadLength = Int(b1 & 0x7F)
            var cursor = 2

            if payloadLength == 126 {
                guard readBuffer.count >= cursor + 2 else { return }
                let hi = Int(readBuffer[readBuffer.startIndex + cursor])
                let lo = Int(readBuffer[readBuffer.startIndex + cursor + 1])
                payloadLength = (hi << 8) | lo
                cursor += 2
            } else if payloadLength == 127 {
                guard readBuffer.count >= cursor + 8 else { return }
                var length64: UInt64 = 0
                for idx in 0..<8 {
                    length64 = (length64 << 8) | UInt64(readBuffer[readBuffer.startIndex + cursor + idx])
                }
                guard length64 <= 1_048_576 else {
                    finishWithDisconnect(WebSocketTunnelError.protocolViolation("Frame exceeded 1 MB limit"))
                    return
                }
                payloadLength = Int(length64)
                cursor += 8
            }

            let maskByteCount = isMasked ? 4 : 0
            let totalFrameBytes = cursor + maskByteCount + payloadLength
            guard readBuffer.count >= totalFrameBytes else { return }

            var payload: Data
            if isMasked {
                let maskStart = readBuffer.startIndex + cursor
                let mask = Array(readBuffer[maskStart ..< maskStart + 4])
                let dataStart = maskStart + 4
                var unmasked = Data(capacity: payloadLength)
                for offset in 0..<payloadLength {
                    unmasked.append(readBuffer[dataStart + offset] ^ mask[offset % 4])
                }
                payload = unmasked
            } else {
                let dataStart = readBuffer.startIndex + cursor
                payload = Data(readBuffer[dataStart ..< dataStart + payloadLength])
            }

            readBuffer.removeSubrange(readBuffer.startIndex ..< readBuffer.startIndex + totalFrameBytes)

            handleParsedFrame(opcode: opcode, isFinal: isFinal, payload: payload)
        }
    }

    private func handleParsedFrame(opcode: UInt8, isFinal: Bool, payload: Data) {
        switch opcode {
        case 0x0: // Continuation frame
            guard let activeOpcode = fragmentedOpcode else { return }
            fragmentedPayload.append(payload)
            if isFinal {
                let completePayload = fragmentedPayload
                fragmentedOpcode = nil
                fragmentedPayload.removeAll(keepingCapacity: true)
                if activeOpcode == 0x1, let text = String(data: completePayload, encoding: .utf8) {
                    emitText(text)
                }
            }

        case 0x1: // Text frame
            if isFinal {
                fragmentedOpcode = nil
                fragmentedPayload.removeAll(keepingCapacity: true)
                if let text = String(data: payload, encoding: .utf8) {
                    emitText(text)
                }
            } else {
                fragmentedOpcode = 0x1
                fragmentedPayload = payload
            }

        case 0x2: // Binary frame
            if isFinal, let text = String(data: payload, encoding: .utf8) {
                emitText(text)
            }

        case 0x8: // Close frame
            try? writeFrame(opcode: 0x8, payload: Data([0x03, 0xE8]))
            finishWithDisconnect(nil)

        case 0x9: // Ping -> reply with Pong carrying exact payload
            try? writeFrame(opcode: 0xA, payload: payload)

        case 0xA: // Pong -> compute wired USB RTT
            let nowNs = DispatchTime.now().uptimeNanoseconds
            let sentNs = pingLock.withLock {
                pendingPingSentUptimeNs.removeValue(forKey: payload)
            }
            if let sentNs, nowNs >= sentNs {
                let rttMs = Double(nowNs - sentNs) / 1_000_000.0
                let handler = stateLock.withLock { onPongRTTHandler }
                handler?(rttMs)
            }

        default:
            break
        }
    }

    private func emitText(_ text: String) {
        let handler = stateLock.withLock { onTextHandler }
        handler?(text)
    }

    private func finishWithDisconnect(_ error: Error?) {
        let teardown: (source: DispatchSourceRead?, handler: (@Sendable (Error?) -> Void)?)? = stateLock.withLock {
            guard !isClosed else { return nil }
            isClosed = true
            let source = readSource
            readSource = nil
            let disconnectHandler = onDisconnectHandler
            onDisconnectHandler = nil
            onTextHandler = nil
            onPongRTTHandler = nil
            return (source, disconnectHandler)
        }
        guard let teardown else { return }

        if let source = teardown.source {
            source.cancel()
        } else {
            finalizeSocketClose()
        }

        teardown.handler?(error)
    }

    private func writeFrame(opcode: UInt8, payload: Data) throws {
        let closed = stateLock.withLock { isClosed }
        guard !closed else {
            throw WebSocketTunnelError.socketClosed
        }
        try writeFrameUnchecked(opcode: opcode, payload: payload)
    }

    private func writeFrameUnchecked(opcode: UInt8, payload: Data) throws {
        var frame = Data(capacity: payload.count + 14)
        frame.append(0x80 | (opcode & 0x0F))

        let length = payload.count
        if length <= 125 {
            frame.append(0x80 | UInt8(length))
        } else if length <= 65_535 {
            frame.append(0x80 | 126)
            frame.append(UInt8((length >> 8) & 0xFF))
            frame.append(UInt8(length & 0xFF))
        } else {
            frame.append(0x80 | 127)
            let len64 = UInt64(length)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((len64 >> shift) & 0xFF))
            }
        }

        let mask: [UInt8] = [
            UInt8.random(in: 0...255),
            UInt8.random(in: 0...255),
            UInt8.random(in: 0...255),
            UInt8.random(in: 0...255)
        ]
        frame.append(contentsOf: mask)

        for (index, byte) in payload.enumerated() {
            frame.append(byte ^ mask[index % 4])
        }

        try writeRawBytes(frame)
    }

    private func writeRawBytes(_ data: Data) throws {
        try writeLock.withLock {
            var totalSent = 0
            while totalSent < data.count {
                let chunkSent = data.withUnsafeBytes { rawBuffer -> Int in
                    guard let base = rawBuffer.baseAddress else { return -1 }
                    return Darwin.send(
                        fileDescriptor,
                        base.advanced(by: totalSent),
                        data.count - totalSent,
                        0
                    )
                }
                if chunkSent > 0 {
                    totalSent += chunkSent
                } else if chunkSent < 0 {
                    if errno == EINTR {
                        continue
                    }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        var pfd = pollfd(fd: fileDescriptor, events: Int16(POLLOUT), revents: 0)
                        _ = Darwin.poll(&pfd, 1, 250)
                        continue
                    }
                    throw WebSocketTunnelError.socketWriteFailed(errno)
                } else {
                    throw WebSocketTunnelError.socketClosed
                }
            }
        }
    }

    private func finalizeSocketClose() {
        _ = Darwin.shutdown(fileDescriptor, SHUT_RDWR)
        _ = Darwin.close(fileDescriptor)
    }
}
