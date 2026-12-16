import Foundation
import Network
import Observation

// MARK: - Local Loopback Controller Server Bridge Abstraction (127.0.0.1:8080)

nonisolated protocol LocalWebSocketBridge: AnyObject, Sendable {
    func connect(
        onTextMessage: @escaping @Sendable (String) -> Void,
        onDisconnected: @escaping @Sendable (Error?) -> Void
    ) async throws
    func sendText(_ text: String) async throws
    func close()
}

nonisolated enum LocalBridgeError: LocalizedError, Sendable {
    case invalidEndpoint
    case connectionFailed(String)
    case notConnected

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid localhost controller endpoint."
        case .connectionFailed(let detail):
            return "Local controller server connection failed: \(detail)"
        case .notConnected:
            return "Local controller server is not connected."
        }
    }
}

/// Strictly loopback WebSocket client connecting `PhoneControllerMac` to the internal Node controller server (`127.0.0.1:8080`).
nonisolated final class NWLoopbackServerBridge: LocalWebSocketBridge, @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let queue = DispatchQueue(label: "com.phonecontroller.localbridge", qos: .userInteractive)
    private let lock = NSLock()

    private var connection: NWConnection?
    private var isClosed = false
    private var hasResumedConnect = false
    private var onTextHandler: (@Sendable (String) -> Void)?
    private var onDisconnectHandler: (@Sendable (Error?) -> Void)?

    init(
        host: String = USBTransportConstants.localControllerServerHost,
        port: UInt16 = USBTransportConstants.localControllerServerPort
    ) {
        self.host = host
        self.port = port
    }

    deinit {
        close()
    }

    func connect(
        onTextMessage: @escaping @Sendable (String) -> Void,
        onDisconnected: @escaping @Sendable (Error?) -> Void
    ) async throws {
        guard let ipAddress = IPv4Address(host),
              ipAddress == .loopback,
              let url = URL(string: "ws://127.0.0.1:\(port)/")
        else {
            throw LocalBridgeError.invalidEndpoint
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true

        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        parameters.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        parameters.prohibitedInterfaceTypes = [.wifi, .cellular, .wiredEthernet]

        let endpoint = NWEndpoint.url(url)
        let nwConnection = NWConnection(to: endpoint, using: parameters)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let accepted = lock.withLock { () -> Bool in
                guard !isClosed else { return false }
                connection = nwConnection
                hasResumedConnect = false
                onTextHandler = onTextMessage
                onDisconnectHandler = onDisconnected
                return true
            }

            guard accepted else {
                nwConnection.cancel()
                continuation.resume(throwing: LocalBridgeError.notConnected)
                return
            }

            nwConnection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let shouldResume = self.lock.withLock { () -> Bool in
                        let first = !self.hasResumedConnect
                        self.hasResumedConnect = true
                        return first
                    }
                    if shouldResume {
                        continuation.resume()
                    }
                    self.receiveLoop(on: nwConnection)

                case .waiting(let nwError):
                    let shouldResume = self.lock.withLock { () -> Bool in
                        let first = !self.hasResumedConnect
                        self.hasResumedConnect = true
                        return first
                    }
                    nwConnection.cancel()
                    let error = LocalBridgeError.connectionFailed("Waiting: \(nwError.localizedDescription)")
                    if shouldResume {
                        continuation.resume(throwing: error)
                    } else {
                        self.emitDisconnect(error)
                    }

                case .failed(let nwError):
                    let shouldResume = self.lock.withLock { () -> Bool in
                        let first = !self.hasResumedConnect
                        self.hasResumedConnect = true
                        return first
                    }
                    let error = LocalBridgeError.connectionFailed(nwError.localizedDescription)
                    if shouldResume {
                        continuation.resume(throwing: error)
                    } else {
                        self.emitDisconnect(error)
                    }

                case .cancelled:
                    let shouldResume = self.lock.withLock { () -> Bool in
                        let first = !self.hasResumedConnect
                        self.hasResumedConnect = true
                        return first
                    }
                    if shouldResume {
                        continuation.resume(throwing: LocalBridgeError.notConnected)
                    } else {
                        self.emitDisconnect(nil)
                    }

                default:
                    break
                }
            }

            nwConnection.start(queue: queue)
        }
    }

    func sendText(_ text: String) async throws {
        let activeConnection: NWConnection? = lock.withLock {
            guard !isClosed else { return nil }
            return connection
        }

        guard let activeConnection else {
            throw LocalBridgeError.notConnected
        }

        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "controllerFrame", metadata: [metadata])
        let payload = Data(text.utf8)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            activeConnection.send(
                content: payload,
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

    func close() {
        let activeConnection: NWConnection? = lock.withLock {
            guard !isClosed else { return nil }
            isClosed = true
            let conn = connection
            connection = nil
            onTextHandler = nil
            onDisconnectHandler = nil
            return conn
        }
        activeConnection?.cancel()
    }

    private func receiveLoop(on nwConnection: NWConnection) {
        nwConnection.receiveMessage { [weak self] content, context, _, error in
            guard let self else { return }
            if let error {
                self.emitDisconnect(error)
                return
            }

            if let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata {
                switch wsMeta.opcode {
                case .text, .binary:
                    if let content, let text = String(data: content, encoding: .utf8) {
                        let handler = self.lock.withLock { self.onTextHandler }
                        handler?(text)
                    }
                case .close:
                    self.emitDisconnect(nil)
                    return
                default:
                    break
                }
            }

            let stillActive = self.lock.withLock { !self.isClosed && self.connection === nwConnection }
            if stillActive {
                self.receiveLoop(on: nwConnection)
            }
        }
    }

    private func emitDisconnect(_ error: Error?) {
        let teardown: (connection: NWConnection?, handler: (@Sendable (Error?) -> Void)?)? = lock.withLock {
            guard !isClosed else { return nil }
            isClosed = true
            let activeConnection = connection
            connection = nil
            let handler = onDisconnectHandler
            onDisconnectHandler = nil
            onTextHandler = nil
            return (activeConnection, handler)
        }
        guard let teardown else { return }

        teardown.connection?.cancel()
        teardown.handler?(error)
    }
}

// MARK: - USB Transport Coordinator

enum USBTransportPhase: Equatable, Sendable {
    case stopped
    case listening
    case discovering(UsbmuxDeviceRecord)
    case connectingTunnel(UsbmuxDeviceRecord)
    case awaitingControllerAuth(UsbmuxDeviceRecord)
    case connected(UsbmuxDeviceRecord)
    case trustRequired(UsbmuxDeviceRecord)
    case error(ConnectionError)
}

@MainActor
@Observable
final class USBTransportCoordinator {
    var phase: USBTransportPhase = .stopped
    var discoveredUSBDevices: [UsbmuxDeviceRecord] = []
    var ignoredNonUSBDevices: [UsbmuxDeviceRecord] = []
    var activeDevice: UsbmuxDeviceRecord?
    var lastLatencyMs: Double?
    var packetRateHz: Int = 0
    var totalPacketsRelayed: UInt64 = 0
    var sessionDurationSeconds: Int = 0
    var lastStatusNote: String = "Awaiting USB-C iPhone attachment"
    private(set) var isGameInputForwardingEnabled: Bool = true

    var onDiagnosticEvent: ((DiagnosticSeverity, String, String) -> Void)?

    private let usbmuxClient: any UsbmuxClientProtocol
    private let localBridgeFactory: @Sendable () -> any LocalWebSocketBridge
    private let listenerPort: UInt16
    private let retryDelayProvider: @Sendable (Int) -> Duration

    private var activeTunnel: (any UsbmuxConnectedTunnel)?
    private var localBridge: (any LocalWebSocketBridge)?
    private var isLocalBridgeConnected = false
    private var pendingBridgeMessages: [String] = []
    private var connectTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var listenToken: UInt64 = 0
    private var generation: UInt64 = 0
    private var isStarted = false
    private var isConnectingOrConnected = false
    private var packetsInCurrentWindow: Int = 0
    private var connectedSince: Date?

    init(
        usbmuxClient: any UsbmuxClientProtocol = SystemUsbmuxClient(),
        localBridgeFactory: @escaping @Sendable () -> any LocalWebSocketBridge = { NWLoopbackServerBridge() },
        listenerPort: UInt16 = USBTransportConstants.iphoneListenerPort,
        retryDelayProvider: @escaping @Sendable (Int) -> Duration = { attempt in
            switch attempt {
            case 0: return .milliseconds(450)
            case 1: return .milliseconds(900)
            default: return .seconds(2)
            }
        }
    ) {
        self.usbmuxClient = usbmuxClient
        self.localBridgeFactory = localBridgeFactory
        self.listenerPort = listenerPort
        self.retryDelayProvider = retryDelayProvider
    }

    var isTunnelEstablished: Bool {
        switch phase {
        case .awaitingControllerAuth, .connected:
            return true
        default:
            return false
        }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        listenToken &+= 1
        generation &+= 1
        phase = .listening
        lastStatusNote = "Listening on \(USBTransportConstants.usbmuxdSocketPath) (USB only)"
        onDiagnosticEvent?(.transport, "usbmuxd", "Subscribed to \(USBTransportConstants.usbmuxdSocketPath) (ConnectionType == USB only).")

        let activeListenToken = listenToken
        usbmuxClient.startListening(
            onEvent: { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.handleUsbmuxEvent(event, token: activeListenToken)
                }
            },
            onError: { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.handleListenError(error, token: activeListenToken)
                }
            }
        )
    }

    func stop() {
        isStarted = false
        listenToken &+= 1
        generation &+= 1
        usbmuxClient.stopListening()
        teardownActiveSession(clearDevices: true)
        phase = .stopped
        lastStatusNote = "USB-C transport stopped"
    }

    /// Synchronous socket teardown called on `applicationWillTerminate` to guarantee zero lingering FDs.
    func stopSynchronously() {
        isStarted = false
        listenToken &+= 1
        generation &+= 1
        usbmuxClient.stopListening()
        connectTask?.cancel()
        connectTask = nil
        pingTask?.cancel()
        pingTask = nil
        telemetryTask?.cancel()
        telemetryTask = nil
        pendingBridgeMessages.removeAll()
        isLocalBridgeConnected = false
        localBridge?.close()
        localBridge = nil
        activeTunnel?.close()
        activeTunnel = nil
        isConnectingOrConnected = false
    }

    func reconnect() {
        guard isStarted else {
            start()
            return
        }
        guard let device = activeDevice ?? discoveredUSBDevices.first else {
            phase = .listening
            lastStatusNote = "Awaiting USB-C iPhone attachment"
            return
        }
        onDiagnosticEvent?(.transport, "USB-C", "Manual reconnect requested for \(device.displayName).")
        teardownActiveSession(clearDevices: false)
        beginConnectionLoop(for: device)
    }

    func disconnectActiveController() {
        guard activeDevice != nil || activeTunnel != nil else { return }
        teardownActiveSession(clearDevices: false)
        if isStarted {
            phase = .listening
            lastStatusNote = "Controller disconnected — click Retry USB to reconnect"
        }
        onDiagnosticEvent?(.transport, "USB-C", "Closed active USB-C controller tunnel.")
    }

    /// Enables or pauses forwarding of live `"controls"` and `"action"` frames to the local game/MIDI server.
    /// When paused while connected, immediately sends a zeroed control packet so held keys do not stick.
    func setGameInputForwardingEnabled(_ enabled: Bool, reason: String? = nil) {
        guard isGameInputForwardingEnabled != enabled else { return }
        isGameInputForwardingEnabled = enabled

        guard !enabled, isStarted, isLocalBridgeConnected, let bridge = localBridge else {
            if let reason, isStarted {
                onDiagnosticEvent?(.info, "Controls", reason)
            }
            return
        }

        let releaseFrame = #"{"type":"controls","sequence":0,"state":{"steering":0,"throttle":0,"brake":0}}"#
        Task { @MainActor in
            try? await bridge.sendText(releaseFrame)
        }
        onDiagnosticEvent?(.info, "Controls", reason ?? "Game keyboard input paused — released held keys.")
    }

    // MARK: - usbmuxd Event Handling

    private func handleUsbmuxEvent(_ event: UsbmuxEvent, token: UInt64) {
        guard isStarted, token == listenToken else { return }

        switch event {
        case .attached(let record):
            if !record.isUSB {
                if !ignoredNonUSBDevices.contains(where: { $0.deviceID == record.deviceID }) {
                    ignoredNonUSBDevices.append(record)
                }
                let typeLabel = record.connectionType.isEmpty ? "Unknown" : record.connectionType
                onDiagnosticEvent?(
                    .warning,
                    "usbmuxd",
                    "Ignored non-USB device #\(record.deviceID) (ConnectionType: \(typeLabel)). Strict USB-C only policy."
                )
                return
            }

            if !discoveredUSBDevices.contains(where: { $0.deviceID == record.deviceID }) {
                discoveredUSBDevices.append(record)
            }
            onDiagnosticEvent?(
                .transport,
                "usbmuxd",
                "Attached USB device #\(record.deviceID) (\(record.linkSpeedDescription))."
            )

            // Duplicate USB connection guard: never open a second tunnel if already active/connecting.
            if let existing = activeDevice {
                if existing.deviceID == record.deviceID && (isConnectingOrConnected || connectTask != nil) {
                    onDiagnosticEvent?(.info, "usbmuxd", "Duplicate attach for active USB device #\(record.deviceID) ignored.")
                } else {
                    onDiagnosticEvent?(.info, "usbmuxd", "Secondary USB device #\(record.deviceID) queued (device #\(existing.deviceID) is active).")
                }
                return
            }

            beginConnectionLoop(for: record)

        case .detached(let deviceID):
            discoveredUSBDevices.removeAll { $0.deviceID == deviceID }
            ignoredNonUSBDevices.removeAll { $0.deviceID == deviceID }

            if activeDevice?.deviceID == deviceID {
                onDiagnosticEvent?(.warning, "USB-C", "Physical USB-C cable disconnected (device #\(deviceID)). Closing sockets.")
                teardownActiveSession(clearDevices: false)

                if let nextDevice = discoveredUSBDevices.first {
                    beginConnectionLoop(for: nextDevice)
                } else if isStarted {
                    phase = .listening
                    lastStatusNote = "USB-C cable disconnected — awaiting iPhone"
                }
            }

        case .result, .pairRecord:
            break
        }
    }

    private func handleListenError(_ error: Error, token: UInt64) {
        guard isStarted, token == listenToken else { return }
        listenToken &+= 1
        teardownActiveSession(clearDevices: true)

        let connError = ConnectionError(
            code: "E-USBMUX-01",
            title: "Apple USB Multiplexer Unavailable",
            message: error.localizedDescription,
            remediation: "Ensure Apple's usbmuxd service is running (/var/run/usbmuxd) and reconnect the USB-C cable."
        )
        phase = .error(connError)
        lastStatusNote = connError.message
        onDiagnosticEvent?(.error, "usbmuxd", connError.message)
    }

    // MARK: - USB Tunnel Connection & Retry Loop

    private func beginConnectionLoop(for device: UsbmuxDeviceRecord) {
        teardownActiveSession(clearDevices: false)
        activeDevice = device
        isConnectingOrConnected = true
        generation &+= 1
        let connGeneration = generation

        phase = .discovering(device)
        lastStatusNote = "Detected \(device.displayName) — verifying USB link"

        connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var attempt = 0

            while !Task.isCancelled && self.isStarted && self.generation == connGeneration {
                self.phase = .connectingTunnel(device)
                self.lastStatusNote = "Dialing iPhone loopback 127.0.0.1:\(self.listenerPort) over USB..."

                do {
                    let tunnel = try await self.usbmuxClient.connect(
                        deviceID: device.deviceID,
                        port: self.listenerPort
                    )

                    guard !Task.isCancelled, self.isStarted, self.generation == connGeneration else {
                        tunnel.close()
                        return
                    }

                    try await tunnel.performHandshake()

                    guard !Task.isCancelled, self.isStarted, self.generation == connGeneration else {
                        tunnel.close()
                        return
                    }

                    self.attachConnectedTunnel(tunnel, for: device, connGeneration: connGeneration)
                    return
                } catch {
                    guard !Task.isCancelled, self.isStarted, self.generation == connGeneration else {
                        return
                    }

                    // If device has no pair record yet, surface clear "Trust This Computer" guidance.
                    if let serial = device.serialNumber, !serial.isEmpty {
                        let trusted = await self.usbmuxClient.hasPairRecord(serialNumber: serial)
                        if !trusted {
                            self.phase = .trustRequired(device)
                            self.lastStatusNote = "Unlock iPhone and tap \"Trust This Computer\""
                            self.onDiagnosticEvent?(
                                .warning,
                                "Trust",
                                "USB device #\(device.deviceID) lacks a usbmuxd pair record. Prompt user to tap Trust on iPhone."
                            )
                        }
                    }

                    if case UsbmuxClientError.connectRejected(_, _, .badDevice) = error {
                        self.onDiagnosticEvent?(.warning, "usbmuxd", error.localizedDescription)
                        self.teardownActiveSession(clearDevices: false)
                        self.phase = .listening
                        return
                    }

                    if attempt == 0 || attempt % 5 == 0 {
                        self.onDiagnosticEvent?(
                            .info,
                            "USB-C",
                            "\(error.localizedDescription) Retrying port \(self.listenerPort)..."
                        )
                    }

                    let delay = self.retryDelayProvider(attempt)
                    attempt += 1
                    try? await Task.sleep(for: delay)
                }
            }
        }
    }

    private func attachConnectedTunnel(
        _ tunnel: any UsbmuxConnectedTunnel,
        for device: UsbmuxDeviceRecord,
        connGeneration: UInt64
    ) {
        activeTunnel = tunnel
        phase = .awaitingControllerAuth(device)
        lastStatusNote = "USB tunnel open — awaiting iPhone pairing or resume"
        onDiagnosticEvent?(
            .transport,
            "USB-C",
            "Opened wired tunnel to \(device.displayName) on port \(listenerPort)."
        )

        tunnel.start(
            onTextMessage: { [weak self] text in
                Task { @MainActor [weak self] in
                    self?.handleTunnelMessage(text, for: device, connGeneration: connGeneration)
                }
            },
            onPongRTT: { [weak self] rttMs in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == connGeneration else { return }
                    self.lastLatencyMs = rttMs
                }
            },
            onDisconnect: { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.handleTunnelDisconnected(error, for: device, connGeneration: connGeneration)
                }
            }
        )

        startTelemetryAndPingLoops(tunnel: tunnel, connGeneration: connGeneration)
    }

    // MARK: - Bidirectional Tunnel <-> Internal Server Relay (127.0.0.1:8080)

    private func handleTunnelMessage(
        _ text: String,
        for device: UsbmuxDeviceRecord,
        connGeneration: UInt64
    ) {
        guard isStarted, generation == connGeneration else { return }

        let messageType = extractJSONStringField("type", from: text)
        if messageType == "controls" {
            packetsInCurrentWindow += 1
            totalPacketsRelayed += 1
        }

        if !isGameInputForwardingEnabled, (messageType == "controls" || messageType == "action") {
            return
        }

        if let existingBridge = localBridge {
            if isLocalBridgeConnected {
                Task { @MainActor [weak self] in
                    do {
                        try await existingBridge.sendText(text)
                    } catch {
                        self?.handleLocalBridgeDisconnected(error, for: device, connGeneration: connGeneration)
                    }
                }
            } else {
                pendingBridgeMessages.append(text)
            }
            return
        }

        // Open localhost Node controller bridge lazily when iPhone begins protocol handshake (`hello`),
        // preventing Node's 60s auth timeout while the user reads the pairing code from the Mac UI.
        let bridge = localBridgeFactory()
        localBridge = bridge
        isLocalBridgeConnected = false
        pendingBridgeMessages = [text]

        Task { @MainActor [weak self] in
            guard let self, self.generation == connGeneration, self.localBridge === bridge else {
                bridge.close()
                return
            }

            do {
                try await bridge.connect(
                    onTextMessage: { [weak self] serverText in
                        Task { @MainActor [weak self] in
                            self?.handleLocalServerMessage(
                                serverText,
                                for: device,
                                connGeneration: connGeneration
                            )
                        }
                    },
                    onDisconnected: { [weak self] error in
                        Task { @MainActor [weak self] in
                            self?.handleLocalBridgeDisconnected(
                                error,
                                for: device,
                                connGeneration: connGeneration
                            )
                        }
                    }
                )

                guard self.generation == connGeneration, self.localBridge === bridge else {
                    bridge.close()
                    return
                }

                self.isLocalBridgeConnected = true
                let queued = self.pendingBridgeMessages
                self.pendingBridgeMessages.removeAll()
                for pendingText in queued {
                    if !self.isGameInputForwardingEnabled {
                        let queuedType = self.extractJSONStringField("type", from: pendingText)
                        if queuedType == "controls" || queuedType == "action" {
                            continue
                        }
                    }
                    try await bridge.sendText(pendingText)
                }
            } catch {
                self.onDiagnosticEvent?(
                    .error,
                    "Bridge",
                    "Could not reach internal server 127.0.0.1:\(USBTransportConstants.localControllerServerPort): \(error.localizedDescription)"
                )
                self.pendingBridgeMessages.removeAll()
                self.isLocalBridgeConnected = false
                self.localBridge?.close()
                self.localBridge = nil
            }
        }
    }

    private func handleLocalServerMessage(
        _ text: String,
        for device: UsbmuxDeviceRecord,
        connGeneration: UInt64
    ) {
        guard isStarted, generation == connGeneration, let tunnel = activeTunnel else { return }

        if let type = extractJSONStringField("type", from: text) {
            switch type {
            case "status":
                if extractJSONBoolField("connected", from: text) == true {
                    phase = .connected(device)
                    connectedSince = Date()
                    sessionDurationSeconds = 0
                    packetsInCurrentWindow = 0
                    lastStatusNote = "Authenticated over USB-C direct tunnel"
                    onDiagnosticEvent?(.transport, "Session", "Controller authenticated over USB-C.")
                }

            case "pairResult":
                if extractJSONBoolField("accepted", from: text) == false {
                    phase = .awaitingControllerAuth(device)
                    lastStatusNote = "Pairing code rejected — enter current 6-digit code"
                    onDiagnosticEvent?(.warning, "Pairing", "iPhone pairing code rejected by controller server.")
                }

            case "resumeResult":
                if extractJSONBoolField("accepted", from: text) == false {
                    phase = .awaitingControllerAuth(device)
                    lastStatusNote = "Saved session expired — enter current 6-digit code"
                    onDiagnosticEvent?(.info, "Pairing", "Saved iPhone session expired; awaiting 6-digit pairing code.")
                }

            default:
                break
            }
        }

        Task {
            try? await tunnel.sendText(text)
        }
    }

    private func handleLocalBridgeDisconnected(
        _ error: Error?,
        for device: UsbmuxDeviceRecord,
        connGeneration: UInt64
    ) {
        guard generation == connGeneration else { return }
        localBridge = nil
        isLocalBridgeConnected = false
        pendingBridgeMessages.removeAll()

        if let error {
            onDiagnosticEvent?(.warning, "Bridge", "Local server connection closed: \(error.localizedDescription)")
        }

        if case .connected = phase {
            phase = .awaitingControllerAuth(device)
            connectedSince = nil
            packetRateHz = 0
            lastStatusNote = "Controller session ended — awaiting re-authentication"
        }
    }

    private func handleTunnelDisconnected(
        _ error: Error?,
        for device: UsbmuxDeviceRecord,
        connGeneration: UInt64
    ) {
        guard generation == connGeneration else { return }
        if let error {
            onDiagnosticEvent?(.warning, "USB-C", "USB tunnel closed: \(error.localizedDescription)")
        } else {
            onDiagnosticEvent?(.info, "USB-C", "iPhone closed USB tunnel connection.")
        }

        teardownActiveSession(clearDevices: false)

        // If device is still physically attached, wait briefly and re-dial port 47890
        // (e.g. if user backgrounded/returned to the iPhone app or retried pairing).
        if isStarted, let attached = discoveredUSBDevices.first(where: { $0.deviceID == device.deviceID }) {
            beginConnectionLoop(for: attached)
        } else if isStarted {
            phase = .listening
            lastStatusNote = "Awaiting USB-C iPhone attachment"
        }
    }

    // MARK: - Telemetry & Teardown

    private func startTelemetryAndPingLoops(
        tunnel: any UsbmuxConnectedTunnel,
        connGeneration: UInt64
    ) {
        pingTask?.cancel()
        pingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == connGeneration else { break }
                try? await tunnel.sendPing()
                try? await Task.sleep(for: .seconds(2))
            }
        }

        telemetryTask?.cancel()
        telemetryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == connGeneration else { break }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, self.generation == connGeneration else { break }
                self.packetRateHz = self.packetsInCurrentWindow
                self.packetsInCurrentWindow = 0
                if let connectedSince = self.connectedSince {
                    self.sessionDurationSeconds = max(0, Int(Date().timeIntervalSince(connectedSince)))
                }
            }
        }
    }

    private func teardownActiveSession(clearDevices: Bool) {
        generation &+= 1
        connectTask?.cancel()
        connectTask = nil
        pingTask?.cancel()
        pingTask = nil
        telemetryTask?.cancel()
        telemetryTask = nil

        pendingBridgeMessages.removeAll()
        isLocalBridgeConnected = false
        localBridge?.close()
        localBridge = nil

        activeTunnel?.close()
        activeTunnel = nil

        activeDevice = nil
        isConnectingOrConnected = false
        connectedSince = nil
        lastLatencyMs = nil
        packetRateHz = 0
        packetsInCurrentWindow = 0
        sessionDurationSeconds = 0

        if clearDevices {
            discoveredUSBDevices.removeAll()
            ignoredNonUSBDevices.removeAll()
        }
    }

    private func extractJSONStringField(_ key: String, from jsonText: String) -> String? {
        guard let data = jsonText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return object[key] as? String
    }

    private func extractJSONBoolField(_ key: String, from jsonText: String) -> Bool? {
        guard let data = jsonText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return object[key] as? Bool
    }
}
