import Darwin
import Foundation

nonisolated enum UsbmuxClientError: LocalizedError, Equatable, Sendable {
    case socketCreationFailed(Int32)
    case socketPathTooLong(String)
    case connectDaemonFailed(path: String, errnoCode: Int32)
    case daemonRejectedListen(Int)
    case connectRejected(deviceID: Int, port: UInt16, result: UsbmuxResultCode)
    case unexpectedDaemonEOF
    case invalidProtocolResponse

    var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let code):
            return "Unable to create usbmuxd Unix socket (errno \(code))."
        case .socketPathTooLong(let path):
            return "usbmuxd socket path too long: \(path)"
        case .connectDaemonFailed(let path, let code):
            return "Unable to connect to \(path) (errno \(code))."
        case .daemonRejectedListen(let code):
            return "usbmuxd rejected Listen request (result \(code))."
        case .connectRejected(let deviceID, let port, let result):
            switch result {
            case .connectionRefused:
                return "iPhone (device \(deviceID)) is not yet listening on port \(port)."
            case .badDevice:
                return "iPhone (device \(deviceID)) is no longer attached over USB."
            default:
                return "usbmuxd Connect to device \(deviceID):\(port) failed (result \(result.rawValue))."
            }
        case .unexpectedDaemonEOF:
            return "usbmuxd closed the socket before replying."
        case .invalidProtocolResponse:
            return "Received malformed plist payload from usbmuxd."
        }
    }
}

nonisolated protocol UsbmuxConnectedTunnel: AnyObject, Sendable {
    func performHandshake(hostHeader: String, timeoutSeconds: TimeInterval) async throws
    func start(
        onTextMessage: @escaping @Sendable (String) -> Void,
        onPongRTT: @escaping @Sendable (Double) -> Void,
        onDisconnect: @escaping @Sendable (Error?) -> Void
    )
    func sendText(_ text: String) async throws
    func sendPing() async throws
    func close()
}

nonisolated extension UsbmuxConnectedTunnel {
    func performHandshake() async throws {
        try await performHandshake(
            hostHeader: "127.0.0.1:\(USBTransportConstants.iphoneListenerPort)",
            timeoutSeconds: 3.0
        )
    }
}

nonisolated protocol UsbmuxClientProtocol: AnyObject, Sendable {
    func startListening(
        onEvent: @escaping @Sendable (UsbmuxEvent) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    )
    func stopListening()
    func hasPairRecord(serialNumber: String) async -> Bool
    func connect(deviceID: Int, port: UInt16) async throws -> any UsbmuxConnectedTunnel
}

/// Native BSD Unix-socket implementation communicating directly with `/var/run/usbmuxd`.
nonisolated final class SystemUsbmuxClient: UsbmuxClientProtocol, @unchecked Sendable {
    let socketPath: String
    private let lock = NSLock()
    private let listenQueue = DispatchQueue(label: "com.phonecontroller.usbmux.listen", qos: .utility)
    private let ioQueue = DispatchQueue(label: "com.phonecontroller.usbmux.io", qos: .userInitiated)

    private var listenSocketFD: Int32 = -1
    private var listenSource: DispatchSourceRead?
    private var listenReadBuffer = Data()
    private var isListeningActive = false
    private var nextTag: UInt32 = 1

    private var onEventHandler: (@Sendable (UsbmuxEvent) -> Void)?
    private var onErrorHandler: (@Sendable (Error) -> Void)?

    private static let ignoreSigPipeOnce: Void = {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
    }()

    init(socketPath: String = USBTransportConstants.usbmuxdSocketPath) {
        _ = Self.ignoreSigPipeOnce
        self.socketPath = socketPath
    }

    deinit {
        stopListening()
    }

    func startListening(
        onEvent: @escaping @Sendable (UsbmuxEvent) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) {
        let shouldStart = lock.withLock { () -> Bool in
            guard !isListeningActive else { return false }
            isListeningActive = true
            onEventHandler = onEvent
            onErrorHandler = onError
            listenReadBuffer.removeAll()
            return true
        }
        guard shouldStart else { return }

        listenQueue.async { [weak self] in
            self?.beginListenSession()
        }
    }

    func stopListening() {
        let cleanup: (source: DispatchSourceRead?, fd: Int32) = lock.withLock {
            isListeningActive = false
            let source = listenSource
            listenSource = nil
            let fd = listenSocketFD
            listenSocketFD = -1
            onEventHandler = nil
            onErrorHandler = nil
            listenReadBuffer.removeAll()
            return (source, fd)
        }

        if let source = cleanup.source {
            source.cancel()
        } else if cleanup.fd >= 0 {
            _ = Darwin.shutdown(cleanup.fd, SHUT_RDWR)
            _ = Darwin.close(cleanup.fd)
        }
    }

    func hasPairRecord(serialNumber: String) async -> Bool {
        guard !serialNumber.isEmpty else { return true }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            ioQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: false)
                    return
                }
                let result = self.blockingCheckPairRecord(serialNumber: serialNumber)
                continuation.resume(returning: result)
            }
        }
    }

    func connect(deviceID: Int, port: UInt16) async throws -> any UsbmuxConnectedTunnel {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<any UsbmuxConnectedTunnel, Error>) in
            ioQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: UsbmuxClientError.unexpectedDaemonEOF)
                    return
                }
                do {
                    let fd = try self.blockingConnectTunnel(deviceID: deviceID, port: port)
                    let tunnel = UsbmuxWebSocketConnection(fileDescriptor: fd)
                    continuation.resume(returning: tunnel)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Listen Socket Lifecycle

    private func beginListenSession() {
        do {
            let fd = try openDaemonSocket()
            let tag = allocateTag()
            let packet = try UsbmuxCodec.encodeListenPacket(tag: tag)
            try writeAll(packet, to: fd)

            var responseBuffer = Data()
            let (respTag, payload) = try readSingleFrame(from: fd, buffer: &responseBuffer, timeoutSeconds: 3.0)
            if let event = UsbmuxCodec.parseEvent(payload: payload, tag: respTag),
               case .result(_, let number) = event,
               number != 0 {
                _ = Darwin.close(fd)
                throw UsbmuxClientError.daemonRejectedListen(number)
            }

            // Configure non-blocking socket for continuous Attached/Detached events
            let flags = Darwin.fcntl(fd, F_GETFL, 0)
            if flags >= 0 {
                _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: listenQueue)
            source.setEventHandler { [weak self] in
                self?.drainListenSocket()
            }
            source.setCancelHandler {
                _ = Darwin.shutdown(fd, SHUT_RDWR)
                _ = Darwin.close(fd)
            }

            let activated = lock.withLock { () -> Bool in
                guard isListeningActive else { return false }
                listenSocketFD = fd
                listenReadBuffer = responseBuffer
                listenSource = source
                return true
            }

            guard activated else {
                _ = Darwin.close(fd)
                return
            }

            source.resume()

            if !responseBuffer.isEmpty {
                listenQueue.async { [weak self] in
                    self?.parseListenBuffer()
                }
            }
        } catch {
            let failure: (active: Bool, handler: (@Sendable (Error) -> Void)?) = lock.withLock {
                let active = isListeningActive
                isListeningActive = false
                let errorHandler = onErrorHandler
                onErrorHandler = nil
                onEventHandler = nil
                return (active, errorHandler)
            }
            if failure.active {
                failure.handler?(error)
            }
        }
    }

    private func drainListenSocket() {
        let state = lock.withLock { (fd: listenSocketFD, active: isListeningActive) }
        guard state.active, state.fd >= 0 else { return }

        var scratch = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.recv(state.fd, &scratch, scratch.count, 0)
            if count > 0 {
                lock.withLock {
                    listenReadBuffer.append(contentsOf: scratch[..<count])
                }
                parseListenBuffer()
            } else if count == 0 {
                emitListenErrorAndStop(UsbmuxClientError.unexpectedDaemonEOF)
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                if errno == EINTR {
                    continue
                }
                emitListenErrorAndStop(UsbmuxClientError.unexpectedDaemonEOF)
                return
            }
        }
    }

    private func parseListenBuffer() {
        while true {
            enum Step {
                case empty
                case error(Error)
                case frame(tag: UInt32, payload: [String: Any], handler: (@Sendable (UsbmuxEvent) -> Void)?)
            }

            let step: Step = lock.withLock {
                var localBuffer = listenReadBuffer
                do {
                    guard let decoded = try UsbmuxCodec.decodeNextFrame(from: &localBuffer) else {
                        return .empty
                    }
                    listenReadBuffer = localBuffer
                    return .frame(tag: decoded.tag, payload: decoded.payload, handler: onEventHandler)
                } catch {
                    return .error(error)
                }
            }

            switch step {
            case .empty:
                return
            case .error(let error):
                emitListenErrorAndStop(error)
                return
            case .frame(let tag, let payload, let handler):
                if let event = UsbmuxCodec.parseEvent(payload: payload, tag: tag) {
                    handler?(event)
                }
            }
        }
    }

    private func emitListenErrorAndStop(_ error: Error) {
        let info = lock.withLock { (active: isListeningActive, handler: onErrorHandler) }
        stopListening()
        if info.active {
            info.handler?(error)
        }
    }

    // MARK: - Blocking Request Helpers (Executed on ioQueue)

    private func blockingConnectTunnel(deviceID: Int, port: UInt16) throws -> Int32 {
        let fd = try openDaemonSocket()
        do {
            let tag = allocateTag()
            let packet = try UsbmuxCodec.encodeConnectPacket(deviceID: deviceID, port: port, tag: tag)
            try writeAll(packet, to: fd)

            var buffer = Data()
            let (respTag, payload) = try readSingleFrame(from: fd, buffer: &buffer, timeoutSeconds: 4.0)
            guard let event = UsbmuxCodec.parseEvent(payload: payload, tag: respTag),
                  case .result(_, let number) = event
            else {
                throw UsbmuxClientError.invalidProtocolResponse
            }

            let code = UsbmuxResultCode(rawNumber: number)
            guard code == .ok else {
                throw UsbmuxClientError.connectRejected(deviceID: deviceID, port: port, result: code)
            }
            return fd
        } catch {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            _ = Darwin.close(fd)
            throw error
        }
    }

    private func blockingCheckPairRecord(serialNumber: String) -> Bool {
        guard let fd = try? openDaemonSocket() else {
            return true
        }
        defer {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            _ = Darwin.close(fd)
        }

        let tag = allocateTag()
        guard let packet = try? UsbmuxCodec.encodeReadPairRecordPacket(pairRecordID: serialNumber, tag: tag),
              (try? writeAll(packet, to: fd)) != nil
        else {
            return true
        }

        var buffer = Data()
        guard let (respTag, payload) = try? readSingleFrame(from: fd, buffer: &buffer, timeoutSeconds: 1.5),
              let event = UsbmuxCodec.parseEvent(payload: payload, tag: respTag)
        else {
            return true
        }

        switch event {
        case .pairRecord(_, let found):
            return found
        case .result(_, let number):
            return number == 0
        case .attached, .detached:
            return true
        }
    }

    private func openDaemonSocket() throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw UsbmuxClientError.socketCreationFailed(errno)
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let utf8Bytes = Array(socketPath.utf8)
        guard utf8Bytes.count < maxPathLen else {
            _ = Darwin.close(fd)
            throw UsbmuxClientError.socketPathTooLong(socketPath)
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            for index in utf8Bytes.indices {
                rawBuffer[index] = utf8Bytes[index]
            }
            rawBuffer[utf8Bytes.count] = 0
        }

        let sockaddrLen = socklen_t(MemoryLayout<sa_family_t>.size + utf8Bytes.count + 1)
        let rc = withUnsafePointer(to: &addr) { addrPtr in
            addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, sockaddrLen)
            }
        }

        guard rc == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            throw UsbmuxClientError.connectDaemonFailed(path: socketPath, errnoCode: err)
        }

        return fd
    }

    private func readSingleFrame(
        from fd: Int32,
        buffer: inout Data,
        timeoutSeconds: TimeInterval
    ) throws -> (tag: UInt32, payload: [String: Any]) {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var scratch = [UInt8](repeating: 0, count: 8192)

        while true {
            if let decoded = try UsbmuxCodec.decodeNextFrame(from: &buffer) {
                return decoded
            }

            let remainingMs = Int32(max(1.0, deadline.timeIntervalSinceNow * 1000.0))
            if deadline.timeIntervalSinceNow <= 0 {
                throw UsbmuxClientError.unexpectedDaemonEOF
            }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, remainingMs)
            if ready <= 0 {
                if ready < 0 && errno == EINTR { continue }
                throw UsbmuxClientError.unexpectedDaemonEOF
            }

            let count = Darwin.recv(fd, &scratch, scratch.count, 0)
            if count == 0 {
                throw UsbmuxClientError.unexpectedDaemonEOF
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw UsbmuxClientError.unexpectedDaemonEOF
            }
            buffer.append(contentsOf: scratch[..<count])
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        var sent = 0
        while sent < data.count {
            let chunk = data.withUnsafeBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
            }
            if chunk > 0 {
                sent += chunk
            } else if chunk < 0 {
                if errno == EINTR { continue }
                throw UsbmuxClientError.connectDaemonFailed(path: socketPath, errnoCode: errno)
            } else {
                throw UsbmuxClientError.unexpectedDaemonEOF
            }
        }
    }

    private func allocateTag() -> UInt32 {
        lock.withLock {
            let tag = nextTag
            nextTag &+= 1
            if nextTag == 0 { nextTag = 1 }
            return tag
        }
    }
}
