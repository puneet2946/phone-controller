import Foundation
import MidiReceiverCore
import Network

/// Dedicated iOS loopback WebSocket listener for wired USB-C communication via `usbmuxd`.
/// Strictly binds `127.0.0.1:47890` over the `.loopback` interface with zero Wi-Fi fallback.
@MainActor
final class USBLoopbackTransport: ControllerTransport {
    static let defaultListenerPort: UInt16 = 47890

    private enum StorageKey {
        static let sessionToken = "PhoneController.usbSessionToken"
    }

    private enum TransportError: LocalizedError {
        case invalidEndpoint
        case noTunnelConnection
        case handshakeTimeout
        case handshakeRejected(String)
        case authenticationRejected(String)
        case invalidResponse
        case connectionClosed

        var errorDescription: String? {
            switch self {
            case .invalidEndpoint:
                return "Invalid USB-C loopback endpoint configuration."
            case .noTunnelConnection:
                return "Waiting for PhoneControllerMac over USB-C cable."
            case .handshakeTimeout:
                return "Timed out waiting for Mac controller server response."
            case let .handshakeRejected(message), let .authenticationRejected(message):
                return message
            case .invalidResponse:
                return "Received an invalid controller protocol response."
            case .connectionClosed:
                return "USB-C tunnel closed."
            }
        }
    }

    private struct WaiterEntry {
        let id: UUID
        let continuation: CheckedContinuation<ServerWireMessage, Error>
    }

    let listenerPort: UInt16

    private let networkQueue = DispatchQueue(label: "com.phonecontroller.ios.usbloopback", qos: .userInteractive)
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var listener: NWListener?
    private var activeConnection: NWConnection?
    private var heartbeatTask: Task<Void, Never>?
    private var authTask: Task<Void, Never>?
    private var listenerRestartTask: Task<Void, Never>?

    private var shouldListen = false
    private var listenerGeneration: UInt64 = 0
    private var connectionGeneration: UInt64 = 0
    private var controlSequence = 0
    private var latestControls = ControlsSnapshot.neutral
    private var pendingPairingCode: String?

    private var incomingServerMessages: [ServerWireMessage] = []
    private var messageWaiters: [WaiterEntry] = []

    private(set) var sessionToken: String? {
        didSet {
            if let sessionToken {
                UserDefaults.standard.set(sessionToken, forKey: StorageKey.sessionToken)
            } else {
                UserDefaults.standard.removeObject(forKey: StorageKey.sessionToken)
            }
        }
    }

    private(set) var isListening = false
    private(set) var hasTunnelConnection = false
    private(set) var isConnected = false
    private(set) var isConnecting = false

    var onStatusChanged: ((_ listening: Bool, _ tunnelOpen: Bool, _ connected: Bool, _ connecting: Bool, _ message: String) -> Void)?
    var onLog: ((String) -> Void)?

    init(listenerPort: UInt16 = USBLoopbackTransport.defaultListenerPort) {
        self.listenerPort = listenerPort
        self.sessionToken = UserDefaults.standard.string(forKey: StorageKey.sessionToken)
    }

    var hasSavedSession: Bool {
        sessionToken != nil
    }

    // MARK: - Listener Lifecycle (127.0.0.1:47890 Only)

    func startListening() {
        shouldListen = true
        listenerRestartTask?.cancel()
        listenerRestartTask = nil

        guard listener == nil else { return }

        guard let loopbackIP = IPv4Address("127.0.0.1"),
              let nwPort = NWEndpoint.Port(rawValue: listenerPort)
        else {
            notifyStatus(message: TransportError.invalidEndpoint.localizedDescription)
            return
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true

        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        parameters.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(loopbackIP),
            port: nwPort
        )

        do {
            let newListener = try NWListener(using: parameters)
            listenerGeneration &+= 1
            let gen = listenerGeneration
            listener = newListener

            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.handleListenerState(state, generation: gen)
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.acceptIncomingConnection(connection, listenerGen: gen)
                }
            }

            newListener.start(queue: networkQueue)
            onLog?("Starting USB-C loopback listener on 127.0.0.1:\(listenerPort)")
        } catch {
            isListening = false
            notifyStatus(message: "Unable to start USB-C listener: \(error.localizedDescription)")
            onLog?("Loopback listener error: \(error.localizedDescription)")
        }
    }

    func stopListening() {
        shouldListen = false
        listenerGeneration &+= 1
        listenerRestartTask?.cancel()
        listenerRestartTask = nil

        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        isListening = false

        teardownActiveConnection(reason: "USB-C listener stopped")
    }

    // MARK: - Pairing & Control Transmission

    func connect(pairingCode: String) {
        if !shouldListen || listener == nil {
            startListening()
        }

        let sanitizedCode = pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sessionToken != nil || (sanitizedCode.count == 6 && sanitizedCode.allSatisfy(\.isNumber)) else {
            notifyStatus(message: "Enter the 6-digit pairing code shown on your Mac.")
            return
        }

        guard let activeConnection, hasTunnelConnection else {
            pendingPairingCode = sanitizedCode
            isConnecting = true
            notifyStatus(message: "Waiting for PhoneControllerMac over USB-C cable...")
            onLog?("Pairing queued — waiting for Mac USB-C tunnel on port \(listenerPort)")
            return
        }

        guard !isConnecting else { return }
        beginAuthentication(on: activeConnection, pairingCode: sanitizedCode)
    }

    func autoResumeIfPossible() {
        guard hasTunnelConnection,
              let activeConnection,
              sessionToken != nil,
              !isConnected,
              !isConnecting
        else {
            return
        }
        beginAuthentication(on: activeConnection, pairingCode: "")
    }

    func updateLatestControls(_ snapshot: ControlsSnapshot) {
        latestControls = snapshot
    }

    func sendControls(_ snapshot: ControlsSnapshot) {
        latestControls = snapshot
        Task { @MainActor [weak self] in
            await self?.transmitControlsSnapshot()
        }
    }

    func sendAction(_ action: ControllerAction) {
        guard isConnected, let activeConnection else { return }
        let message = ClientWireMessage.action(actionId: UUID().uuidString, action: action)

        Task { @MainActor [weak self] in
            do {
                try await self?.sendWireMessage(message, on: activeConnection)
            } catch {
                self?.handleTransportFailure(error)
            }
        }
    }

    func disconnect() {
        pendingPairingCode = nil
        teardownActiveConnection(reason: hasTunnelConnection ? "Disconnected" : "Waiting for USB-C link")
        onLog?("Disconnected controller session")
    }

    func forgetSession() {
        sessionToken = nil
        pendingPairingCode = nil
        teardownActiveConnection(reason: "Saved pairing cleared. Enter the 6-digit code.")
        onLog?("Cleared saved USB-C session token")
    }

    // MARK: - NWListener & NWConnection State Handling

    private func handleListenerState(_ state: NWListener.State, generation: UInt64) {
        guard generation == listenerGeneration else { return }

        switch state {
        case .ready:
            isListening = true
            if !hasTunnelConnection {
                notifyStatus(message: "Plug in USB-C cable & open PhoneControllerMac")
            }
            onLog?("Loopback WebSocket listener active on 127.0.0.1:\(listenerPort)")

        case .waiting(let error):
            isListening = false
            notifyStatus(message: "Loopback listener waiting: \(error.localizedDescription)")

        case .failed(let error):
            isListening = false
            listener?.cancel()
            listener = nil
            onLog?("Loopback listener failed: \(error.localizedDescription)")
            notifyStatus(message: "USB-C listener interrupted — restarting...")

            if shouldListen {
                listenerRestartTask?.cancel()
                listenerRestartTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(400))
                    guard let self, self.shouldListen else { return }
                    self.startListening()
                }
            }

        case .cancelled:
            isListening = false

        default:
            break
        }
    }

    private func acceptIncomingConnection(_ connection: NWConnection, listenerGen: UInt64) {
        guard shouldListen, listenerGen == listenerGeneration else {
            connection.cancel()
            return
        }

        // Replace any previous stale tunnel cleanly so duplicate tunnels cannot linger.
        teardownActiveConnection(reason: "Incoming USB-C tunnel detected...")

        connectionGeneration &+= 1
        let connGen = connectionGeneration
        activeConnection = connection

        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleConnectionState(state, connection: connection, generation: connGen)
            }
        }

        connection.start(queue: networkQueue)
        onLog?("Accepted wired loopback connection from usbmuxd")
    }

    private func handleConnectionState(
        _ state: NWConnection.State,
        connection: NWConnection,
        generation: UInt64
    ) {
        guard generation == connectionGeneration, activeConnection === connection else { return }

        switch state {
        case .ready:
            hasTunnelConnection = true
            startReceiveLoop(on: connection, generation: generation)

            if sessionToken != nil {
                beginAuthentication(on: connection, pairingCode: "")
            } else if let queuedCode = pendingPairingCode, queuedCode.count == 6 {
                pendingPairingCode = nil
                beginAuthentication(on: connection, pairingCode: queuedCode)
            } else {
                isConnecting = false
                notifyStatus(message: "USB-C connected — enter 6-digit pairing code")
            }

        case .failed(let error):
            handleConnectionEnded(connection: connection, generation: generation, error: error)

        case .cancelled:
            handleConnectionEnded(connection: connection, generation: generation, error: nil)

        default:
            break
        }
    }

    // MARK: - Protocol Handshake & Messaging

    private func beginAuthentication(on connection: NWConnection, pairingCode: String) {
        authTask?.cancel()
        isConnecting = true
        notifyStatus(message: "Authenticating with PhoneControllerMac...")

        let capturedGen = connectionGeneration
        authTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.sendWireMessage(.hello(), on: connection)

                let helloReply = try await self.receiveNextServerMessageWithTimeout(seconds: 6.0)
                guard case let .helloResult(accepted, _, reason) = helloReply, accepted else {
                    let msg = Self.extractRejectionMessage(from: helloReply) ?? "Protocol handshake rejected."
                    throw TransportError.handshakeRejected(msg)
                }
                _ = reason

                if let token = self.sessionToken {
                    try await self.sendWireMessage(.resume(sessionToken: token), on: connection)
                } else {
                    try await self.sendWireMessage(.pair(pairingCode: pairingCode), on: connection)
                }

                let authReply = try await self.receiveNextServerMessageWithTimeout(seconds: 8.0)
                switch authReply {
                case let .pairResult(accepted, token, reason):
                    guard accepted, let token else {
                        throw TransportError.authenticationRejected(reason ?? "Invalid pairing code.")
                    }
                    self.sessionToken = token

                case let .resumeResult(accepted, reason):
                    guard accepted else {
                        self.sessionToken = nil
                        throw TransportError.authenticationRejected(reason ?? "Saved session expired. Enter 6-digit code.")
                    }

                case let .error(_, message):
                    throw TransportError.authenticationRejected(message)

                default:
                    throw TransportError.invalidResponse
                }

                let statusReply = try await self.receiveNextServerMessageWithTimeout(seconds: 6.0)
                guard case let .status(connected, statusMessage) = statusReply, connected else {
                    throw TransportError.handshakeRejected("Controller server did not confirm active session.")
                }

                guard self.connectionGeneration == capturedGen, self.activeConnection === connection else { return }

                self.isConnected = true
                self.isConnecting = false
                self.controlSequence = 0
                self.notifyStatus(message: statusMessage)
                self.onLog?("Authenticated over wired USB-C link")

                self.startHeartbeatLoop(on: connection, generation: capturedGen)
            } catch is CancellationError {
                return
            } catch {
                guard self.connectionGeneration == capturedGen else { return }
                self.onLog?("USB-C handshake failed: \(error.localizedDescription)")
                // Close only this tunnel connection (keeping NWListener alive) so Mac re-dials cleanly
                // with zero stale protocol state on the internal Node server.
                self.teardownActiveConnection(reason: error.localizedDescription)
            }
        }
    }

    private func startHeartbeatLoop(on connection: NWConnection, generation: UInt64) {
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self,
                      self.connectionGeneration == generation,
                      self.activeConnection === connection,
                      self.isConnected
                else {
                    break
                }
                await self.transmitControlsSnapshot()
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    private func transmitControlsSnapshot() async {
        guard isConnected, let connection = activeConnection else { return }
        controlSequence += 1
        let message = ClientWireMessage.controls(sequence: controlSequence, state: latestControls)

        do {
            try await sendWireMessage(message, on: connection)
        } catch {
            handleTransportFailure(error)
        }
    }

    private func sendWireMessage(_ message: ClientWireMessage, on connection: NWConnection) async throws {
        let data = try encoder.encode(message)
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "wireMessage", metadata: [metadata])

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(
                content: data,
                contentContext: context,
                isComplete: true,
                completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            )
        }
    }

    private func startReceiveLoop(on connection: NWConnection, generation: UInt64) {
        connection.receiveMessage { [weak self] content, context, _, error in
            Task { @MainActor [weak self] in
                guard let self,
                      self.connectionGeneration == generation,
                      self.activeConnection === connection
                else {
                    return
                }

                if let error {
                    self.handleConnectionEnded(connection: connection, generation: generation, error: error)
                    return
                }

                if let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                    as? NWProtocolWebSocket.Metadata {
                    switch wsMeta.opcode {
                    case .text, .binary:
                        if let content,
                           let decoded = try? self.decoder.decode(ServerWireMessage.self, from: content) {
                            self.routeIncomingServerMessage(decoded, connection: connection)
                        }
                    case .close:
                        self.handleConnectionEnded(connection: connection, generation: generation, error: nil)
                        return
                    default:
                        break
                    }
                }

                self.startReceiveLoop(on: connection, generation: generation)
            }
        }
    }

    private func routeIncomingServerMessage(_ message: ServerWireMessage, connection: NWConnection) {
        if !messageWaiters.isEmpty {
            let waiter = messageWaiters.removeFirst()
            waiter.continuation.resume(returning: message)
            return
        }

        if isConnecting {
            incomingServerMessages.append(message)
            return
        }

        switch message {
        case let .status(connected, text) where !connected:
            isConnected = false
            heartbeatTask?.cancel()
            heartbeatTask = nil
            notifyStatus(message: text)
            if activeConnection === connection {
                teardownActiveConnection(reason: text)
            }

        case let .error(_, text):
            notifyStatus(message: text)
            onLog?("Server error: \(text)")

        default:
            break
        }
    }

    private func receiveNextServerMessageWithTimeout(seconds: TimeInterval) async throws -> ServerWireMessage {
        if !incomingServerMessages.isEmpty {
            return incomingServerMessages.removeFirst()
        }

        let waiterID = UUID()
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.failWaiter(id: waiterID, error: TransportError.handshakeTimeout)
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ServerWireMessage, Error>) in
                if !self.incomingServerMessages.isEmpty {
                    let message = self.incomingServerMessages.removeFirst()
                    continuation.resume(returning: message)
                    return
                }
                self.messageWaiters.append(WaiterEntry(id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.failWaiter(id: waiterID, error: CancellationError())
            }
        }
    }

    private func failWaiter(id: UUID, error: Error) {
        guard let index = messageWaiters.firstIndex(where: { $0.id == id }) else { return }
        let entry = messageWaiters.remove(at: index)
        entry.continuation.resume(throwing: error)
    }

    private func handleTransportFailure(_ error: Error) {
        guard isConnected || isConnecting else { return }
        let msg = "USB-C connection lost: \(error.localizedDescription)"
        onLog?(msg)
        teardownActiveConnection(reason: msg)
    }

    private func handleConnectionEnded(connection: NWConnection, generation: UInt64, error: Error?) {
        guard generation == connectionGeneration, activeConnection === connection else { return }
        let message: String
        if let error {
            message = "USB-C tunnel closed: \(error.localizedDescription)"
        } else {
            message = "Mac USB-C tunnel closed — awaiting reconnect"
        }
        teardownActiveConnection(reason: message)
    }

    private func teardownActiveConnection(reason: String) {
        connectionGeneration &+= 1
        authTask?.cancel()
        authTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil

        let waiters = messageWaiters
        messageWaiters.removeAll()
        incomingServerMessages.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(throwing: TransportError.connectionClosed)
        }

        activeConnection?.stateUpdateHandler = nil
        activeConnection?.cancel()
        activeConnection = nil

        hasTunnelConnection = false
        isConnected = false
        isConnecting = false
        notifyStatus(message: reason)
    }

    private func notifyStatus(message: String) {
        onStatusChanged?(isListening, hasTunnelConnection, isConnected, isConnecting, message)
    }

    private static func extractRejectionMessage(from message: ServerWireMessage) -> String? {
        switch message {
        case let .helloResult(_, _, reason):
            return reason
        case let .error(_, text):
            return text
        default:
            return nil
        }
    }
}
