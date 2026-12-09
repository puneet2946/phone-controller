import Foundation
import MidiReceiverCore

@MainActor
final class WebSocketControllerTransport: ControllerTransport {
    private enum StorageKey {
        static let serverHost = "PhoneController.serverHost"
        static let sessionToken = "PhoneController.sessionToken"
    }

    private enum ConnectionError: LocalizedError {
        case invalidURL
        case handshakeRejected(String)
        case authenticationRejected(String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "Invalid Mac IP address."
            case let .handshakeRejected(message), let .authenticationRejected(message):
                return message
            case .invalidResponse:
                return "Received an invalid server response."
            }
        }
    }

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var webSocket: URLSessionWebSocketTask?
    private var heartbeatTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var controlSequence = 0
    private var latestControls = ControlsSnapshot.neutral

    var serverHost: String {
        didSet {
            UserDefaults.standard.set(serverHost, forKey: StorageKey.serverHost)
        }
    }

    private(set) var sessionToken: String? {
        didSet {
            if let sessionToken {
                UserDefaults.standard.set(sessionToken, forKey: StorageKey.sessionToken)
            } else {
                UserDefaults.standard.removeObject(forKey: StorageKey.sessionToken)
            }
        }
    }

    private(set) var isConnected = false
    private(set) var isConnecting = false

    var onStatusChanged: ((_ connected: Bool, _ isConnecting: Bool, _ message: String) -> Void)?
    var onLog: ((String) -> Void)?

    init() {
        self.serverHost = UserDefaults.standard.string(forKey: StorageKey.serverHost) ?? "10.7.31.10"
        self.sessionToken = UserDefaults.standard.string(forKey: StorageKey.sessionToken)
    }

    var hasSavedSession: Bool {
        sessionToken != nil
    }

    func connect(pairingCode: String) {
        guard !isConnecting else { return }

        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            onStatusChanged?(false, false, "Enter your Mac's IP address.")
            return
        }

        guard sessionToken != nil || pairingCode.count == 6 else {
            onStatusChanged?(false, false, "Enter the six-digit pairing code.")
            return
        }

        serverHost = host
        isConnecting = true
        onStatusChanged?(false, true, "Connecting to Mac...")

        Task { @MainActor [weak self] in
            await self?.establishConnection(host: host, pairingCode: pairingCode)
        }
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
        guard isConnected, let task = webSocket else { return }
        let message = ClientWireMessage.action(actionId: UUID().uuidString, action: action)

        Task { @MainActor [weak self] in
            do {
                try await self?.sendWireMessage(message, using: task)
            } catch {
                self?.handleSocketFailure(error)
            }
        }
    }

    func disconnect() {
        disconnectSocketOnly()
        isConnecting = false
        onStatusChanged?(false, false, "Disconnected")
        onLog?("Disconnected from Mac server")
    }

    func forgetSession() {
        disconnect()
        sessionToken = nil
        onStatusChanged?(false, false, "Pairing cleared. Enter a new code.")
    }

    private func establishConnection(host: String, pairingCode: String) async {
        disconnectSocketOnly()

        guard let url = URL(string: "ws://\(host):8080") else {
            isConnecting = false
            onStatusChanged?(false, false, ConnectionError.invalidURL.localizedDescription)
            return
        }

        let task = URLSession.shared.webSocketTask(with: url)
        webSocket = task
        task.resume()

        do {
            try await sendWireMessage(.hello(), using: task)

            guard case let .helloResult(accepted, _, reason) = try await receiveWireMessage(from: task),
                  accepted else {
                throw ConnectionError.handshakeRejected("Protocol handshake failed.")
            }
            _ = reason

            if let token = sessionToken {
                try await sendWireMessage(.resume(sessionToken: token), using: task)
            } else {
                try await sendWireMessage(.pair(pairingCode: pairingCode), using: task)
            }

            let authReply = try await receiveWireMessage(from: task)
            switch authReply {
            case let .pairResult(accepted, token, reason):
                guard accepted, let token else {
                    throw ConnectionError.authenticationRejected(reason ?? "Pairing failed.")
                }
                sessionToken = token

            case let .resumeResult(accepted, reason):
                guard accepted else {
                    sessionToken = nil
                    throw ConnectionError.authenticationRejected(reason ?? "Session expired. Pair again.")
                }

            case let .error(_, message):
                throw ConnectionError.authenticationRejected(message)

            default:
                throw ConnectionError.invalidResponse
            }

            guard case let .status(connected, message) = try await receiveWireMessage(from: task),
                  connected else {
                throw ConnectionError.handshakeRejected("Server did not confirm connection.")
            }

            isConnected = true
            isConnecting = false
            controlSequence = 0
            onStatusChanged?(true, false, message)
            onLog?("Authenticated with Mac server")

            heartbeatTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self else { break }
                    await self.transmitControlsSnapshot()
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }

            receiveTask = Task { @MainActor [weak self] in
                await self?.listenForServerMessages(using: task)
            }
        } catch {
            task.cancel(with: .goingAway, reason: nil)
            if webSocket === task {
                webSocket = nil
            }
            isConnected = false
            isConnecting = false
            onStatusChanged?(false, false, error.localizedDescription)
            onLog?("Server connection failed: \(error.localizedDescription)")
        }
    }

    private func transmitControlsSnapshot() async {
        guard isConnected, let task = webSocket else { return }

        controlSequence += 1
        let payload = ClientWireMessage.controls(sequence: controlSequence, state: latestControls)

        do {
            try await sendWireMessage(payload, using: task)
        } catch {
            handleSocketFailure(error)
        }
    }

    private func sendWireMessage(
        _ message: ClientWireMessage,
        using task: URLSessionWebSocketTask
    ) async throws {
        let data = try encoder.encode(message)
        guard let json = String(data: data, encoding: .utf8) else {
            throw ConnectionError.invalidResponse
        }
        try await task.send(.string(json))
    }

    private func receiveWireMessage(
        from task: URLSessionWebSocketTask
    ) async throws -> ServerWireMessage {
        let message = try await task.receive()
        let data: Data

        switch message {
        case let .string(text):
            data = Data(text.utf8)
        case let .data(received):
            data = received
        @unknown default:
            throw ConnectionError.invalidResponse
        }

        return try decoder.decode(ServerWireMessage.self, from: data)
    }

    private func listenForServerMessages(using task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await receiveWireMessage(from: task)
                switch message {
                case let .status(connected, text) where !connected:
                    isConnected = false
                    onStatusChanged?(false, false, text)
                    return

                case let .error(_, text):
                    onStatusChanged?(isConnected, false, text)

                default:
                    break
                }
            } catch {
                handleSocketFailure(error)
                return
            }
        }
    }

    private func handleSocketFailure(_ error: Error) {
        guard isConnected || isConnecting else { return }
        isConnected = false
        isConnecting = false
        heartbeatTask?.cancel()
        heartbeatTask = nil
        let msg = "Connection lost: \(error.localizedDescription)"
        onStatusChanged?(false, false, msg)
        onLog?(msg)
    }

    private func disconnectSocketOnly() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocket?.cancel(with: .goingAway, reason: nil)
        webSocket = nil
        isConnected = false
    }
}
