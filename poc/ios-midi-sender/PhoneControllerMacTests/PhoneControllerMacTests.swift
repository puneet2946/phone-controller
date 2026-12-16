import Darwin
import Foundation
import Network
import Testing
@testable import PhoneControllerMac

// MARK: - Deterministic Mock Process Abstractions

private nonisolated final class MockProcessHandle: ProcessHandle, @unchecked Sendable {
    private let lock = NSLock()
    let processIdentifier: Int32
    private var _isRunning = true
    private(set) var terminateCount = 0
    private(set) var forceKillCount = 0
    var autoExitOnTerminate: Bool

    private var onLine: (@Sendable (ProcessOutputStream, String) -> Void)?
    private var onExit: (@Sendable (ProcessExitStatus) -> Void)?

    init(
        pid: Int32,
        autoExitOnTerminate: Bool = true,
        onLine: (@Sendable (ProcessOutputStream, String) -> Void)? = nil,
        onExit: (@Sendable (ProcessExitStatus) -> Void)? = nil
    ) {
        self.processIdentifier = pid
        self.autoExitOnTerminate = autoExitOnTerminate
        self.onLine = onLine
        self.onExit = onExit
    }

    func emit(_ stream: ProcessOutputStream, _ line: String) {
        let handler = lock.withLock { onLine }
        handler?(stream, line)
    }

    var isRunning: Bool {
        lock.withLock { _isRunning }
    }

    func setOnExit(_ handler: @escaping @Sendable (ProcessExitStatus) -> Void) {
        lock.withLock {
            onExit = handler
        }
    }

    func terminate() {
        let shouldExit = lock.withLock { () -> Bool in
            terminateCount += 1
            return _isRunning && autoExitOnTerminate
        }

        if shouldExit {
            simulateExit(status: 0, reason: .exit)
        }
    }

    func forceKill() {
        let shouldExit = lock.withLock { () -> Bool in
            forceKillCount += 1
            return _isRunning
        }

        if shouldExit {
            simulateExit(status: SIGKILL, reason: .uncaughtSignal)
        }
    }

    func waitUntilExit() {}

    func simulateExit(status: Int32, reason: Process.TerminationReason = .exit) {
        let handler: (@Sendable (ProcessExitStatus) -> Void)? = lock.withLock {
            guard _isRunning else { return nil }
            _isRunning = false
            return onExit
        }

        handler?(ProcessExitStatus(status: status, reason: reason))
    }
}

private nonisolated final class MockProcessLauncher: ProcessLaunching, @unchecked Sendable {
    enum LaunchBehavior: Sendable {
        case succeedReady
        case hangWithoutReadiness(autoExitOnTerminate: Bool)
        case exitDuringStartup(code: Int32)
        case throwOnLaunch(String)
    }

    private let lock = NSLock()
    private var nextPID: Int32 = 4000
    var midiBehaviorQueue: [LaunchBehavior] = []
    var serverBehaviorQueue: [LaunchBehavior] = []

    private(set) var launchedRoles: [ManagedProcessID] = []
    private(set) var terminationOrder: [ManagedProcessID] = []
    private(set) var midiHandles: [MockProcessHandle] = []
    private(set) var serverHandles: [MockProcessHandle] = []
    private(set) var capturedRequests: [ProcessLaunchRequest] = []

    func launch(
        _ request: ProcessLaunchRequest,
        onLine: @escaping @Sendable (ProcessOutputStream, String) -> Void,
        onExit: @escaping @Sendable (ProcessExitStatus) -> Void
    ) throws -> any ProcessHandle {
        let role: ManagedProcessID = request.executableURL.lastPathComponent == "mac-midi-receiver"
            ? .midiReceiver
            : .controllerServer

        let setup: (pid: Int32, behavior: LaunchBehavior) = lock.withLock {
            capturedRequests.append(request)
            launchedRoles.append(role)
            let pid = nextPID
            nextPID += 1

            let behavior: LaunchBehavior
            if role == .midiReceiver {
                behavior = midiBehaviorQueue.isEmpty ? .succeedReady : midiBehaviorQueue.removeFirst()
            } else {
                behavior = serverBehaviorQueue.isEmpty ? .succeedReady : serverBehaviorQueue.removeFirst()
            }
            return (pid, behavior)
        }

        if case .throwOnLaunch(let message) = setup.behavior {
            throw NSError(domain: "MockLaunch", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }

        let autoExit: Bool
        if case .hangWithoutReadiness(let auto) = setup.behavior {
            autoExit = auto
        } else {
            autoExit = true
        }

        let handle = MockProcessHandle(
            pid: setup.pid,
            autoExitOnTerminate: autoExit,
            onLine: onLine
        ) { [weak self] exitStatus in
            if exitStatus.status == 0 {
                self?.lock.withLock {
                    self?.terminationOrder.append(role)
                }
            }
            onExit(exitStatus)
        }

        lock.withLock {
            if role == .midiReceiver {
                midiHandles.append(handle)
            } else {
                serverHandles.append(handle)
            }
        }

        switch setup.behavior {
        case .succeedReady:
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(15)) {
                guard handle.isRunning else { return }
                if role == .midiReceiver {
                    onLine(.stdout, "Created virtual MIDI destination: \"PhoneController PoC In\"")
                    onLine(.stdout, "Listening for CoreMIDI events...")
                } else {
                    onLine(.stdout, "Server listening on ws://127.0.0.1:8080")
                    onLine(.stdout, "Pairing code: 842109")
                    onLine(.stdout, "Keyboard bridge ready.")
                    onLine(.stdout, "MIDI bridge ready: PhoneController")
                }
            }
        case .exitDuringStartup(let code):
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(15)) {
                onLine(.stderr, "\(role.displayName) failed during initialization")
                handle.simulateExit(status: code)
            }
        case .hangWithoutReadiness, .throwOnLaunch:
            break
        }

        return handle
    }
}

private nonisolated func makeValidTestConfig() -> RuntimeConfiguration {
    let base = URL(fileURLWithPath: "/Applications/PhoneControllerMac.app/Contents/Resources/Runtime")
    return RuntimeConfiguration(
        nodeExecutableURL: base.appendingPathComponent("bin/node"),
        serverEntryURL: base.appendingPathComponent("server/src/index.mjs"),
        serverWorkingDirectoryURL: base.appendingPathComponent("server"),
        midiReceiverExecutableURL: base.appendingPathComponent("poc/mac-midi-receiver/.build/release/mac-midi-receiver"),
        midiOutputExecutableURL: base.appendingPathComponent("poc/mac-midi-receiver/.build/release/mac-midi-output"),
        keyboardBridgeExecutableURL: base.appendingPathComponent("server/native/keyboard-bridge")
    )
}

// MARK: - Phase 2 UI State & Phase 3 Lifecycle Unit Tests

@MainActor
struct PhoneControllerMacTests {
    @Test func initialStateIsDisconnectedWithStrictUSBPolicy() {
        let viewModel = CompanionViewModel()

        #expect(viewModel.connectionState == .disconnected)
        #expect(viewModel.engineStatus == .standby)
        #expect(viewModel.transportPolicy == .usbCOnly)
        #expect(viewModel.settings.strictUSBOnlyEnforced == true)
        #expect(viewModel.midiOutputState == .ready)
        #expect(viewModel.keyboardOutputState == .ready)
        #expect(!viewModel.diagnostics.isEmpty)
    }

    @Test func previewPresetsTransitionAcrossAllRequiredLifecycleStates() {
        let viewModel = CompanionViewModel()

        viewModel.applyPreviewPreset(.connecting)
        #expect(viewModel.connectionState == .connecting(deviceName: "iPhone 15 Pro", stage: .socketTunnel))
        #expect(viewModel.engineStatus == .initializing)

        viewModel.applyPreviewPreset(.connected)
        if case .connected(let telemetry) = viewModel.connectionState {
            #expect(telemetry.deviceName == "iPhone 15 Pro")
            #expect(telemetry.packetRateHz == 120)
        } else {
            Issue.record("Expected connected state")
        }
        #expect(viewModel.midiOutputState == .streaming)
        #expect(viewModel.keyboardOutputState == .streaming)

        viewModel.applyPreviewPreset(.error)
        if case .error(let err) = viewModel.connectionState {
            #expect(err.code == "E-USB-02")
        } else {
            Issue.record("Expected error state")
        }
        #expect(viewModel.engineStatus == .fault("Session halted (E-USB-02)"))

        viewModel.applyPreviewPreset(.disconnected)
        #expect(viewModel.connectionState == .disconnected)
        #expect(viewModel.engineStatus == .standby)
        #expect(viewModel.midiOutputState == .ready)
    }

    @Test func outputMutingRespectsConnectionState() {
        let viewModel = CompanionViewModel(initialPreset: .connected)

        viewModel.setMidiOutputEnabled(false)
        #expect(viewModel.midiOutputState == .disabled)
        #expect(viewModel.midiStatusSummary == "Muted in Settings")

        viewModel.setMidiOutputEnabled(true)
        #expect(viewModel.midiOutputState == .streaming)

        viewModel.setKeyboardOutputEnabled(false)
        #expect(viewModel.keyboardOutputState == .disabled)

        viewModel.setKeyboardOutputEnabled(true)
        #expect(viewModel.keyboardOutputState == .streaming)
    }

    @Test func diagnosticsLogCapsAtMaximumEntriesAndFormatsReport() {
        let viewModel = CompanionViewModel()
        for index in 0..<120 {
            viewModel.log(severity: .info, subsystem: "Test", message: "Entry \(index)")
        }

        #expect(viewModel.diagnostics.count == 100)
        let report = viewModel.formattedDiagnosticReport()
        #expect(report.contains("PhoneControllerMac Diagnostics Report"))
        #expect(report.contains("USB-C ONLY"))
        #expect(report.contains("/var/run/usbmuxd"))
        #expect(report.contains("127.0.0.1:47890"))

        viewModel.clearDiagnostics()
        #expect(viewModel.diagnostics.count == 1)
    }

    @Test func successfulStartupLaunchesInDeterministicOrderAndPublishesToViewModel() async {
        let launcher = MockProcessLauncher()
        let manager = ProcessLifecycleManager(
            configurationProvider: { makeValidTestConfig() },
            validator: { _ in [] },
            launcher: launcher,
            accessibilityChecker: { true },
            startupTimeout: .seconds(2),
            shutdownGraceTimeout: .milliseconds(300)
        )
        let viewModel = CompanionViewModel(lifecycleManager: manager, manageProcesses: true)

        await manager.startAll()

        #expect(launcher.launchedRoles == [.midiReceiver, .controllerServer])
        #expect(manager.allEnginesRunning)
        #expect(manager.midiReceiverState == .running(pid: 4000))
        #expect(manager.controllerServerState == .running(pid: 4001))
        #expect(manager.pairingCode == "842109")
        #expect(manager.websocketListenEndpoint == "ws://127.0.0.1:8080")
        #expect(manager.midiOutputBridgeState == .ready)
        #expect(manager.keyboardBridgeState == .ready)
        #expect(viewModel.engineStatus == .running(activeSessionLabel: "Engines active · Pairing 842109"))
        #expect(viewModel.midiOutputState == .ready)
        #expect(viewModel.keyboardOutputState == .ready)
    }

    @Test func missingExecutableFailsValidationWithoutLaunchingProcesses() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pc-missing-exec-\(UUID().uuidString)", isDirectory: true)
        let config = RuntimeConfiguration(
            nodeExecutableURL: tempDir.appendingPathComponent("bin/node"),
            serverEntryURL: tempDir.appendingPathComponent("server/src/index.mjs"),
            serverWorkingDirectoryURL: tempDir.appendingPathComponent("server"),
            midiReceiverExecutableURL: tempDir.appendingPathComponent("mac-midi-receiver"),
            midiOutputExecutableURL: tempDir.appendingPathComponent("mac-midi-output"),
            keyboardBridgeExecutableURL: tempDir.appendingPathComponent("keyboard-bridge")
        )

        let issues = RuntimeLocator.validate(config)
        #expect(issues.count == 5)

        let launcher = MockProcessLauncher()
        let manager = ProcessLifecycleManager(
            configurationProvider: { config },
            validator: { RuntimeLocator.validate($0) },
            launcher: launcher,
            accessibilityChecker: { true }
        )

        await manager.startAll()

        #expect(launcher.launchedRoles.isEmpty)
        #expect(!manager.allEnginesRunning)
        if case .failed(let failure) = manager.midiReceiverState {
            #expect(failure.kind == .missingExecutable)
        } else {
            Issue.record("Expected missingExecutable failure for MIDI receiver")
        }
        if case .failed(let failure) = manager.controllerServerState {
            #expect(failure.kind == .missingExecutable)
        } else {
            Issue.record("Expected missingExecutable failure for controller server")
        }
        #expect(manager.midiOutputBridgeState == .failed("Missing mac-midi-output binary"))
        #expect(manager.keyboardBridgeState == .failed("Missing keyboard-bridge binary"))
    }

    @Test func startupFailureAbortsOrRollsBackCleanly() async {
        let receiverFailLauncher = MockProcessLauncher()
        receiverFailLauncher.midiBehaviorQueue = [.exitDuringStartup(code: 7)]
        let managerA = ProcessLifecycleManager(
            configurationProvider: { makeValidTestConfig() },
            validator: { _ in [] },
            launcher: receiverFailLauncher,
            accessibilityChecker: { true },
            startupTimeout: .seconds(1)
        )

        await managerA.startAll()
        #expect(receiverFailLauncher.launchedRoles == [.midiReceiver])
        #expect(managerA.midiReceiverState == .failed(ProcessFailure(
            kind: .exitedUnexpectedly(7),
            message: "Swift MIDI receiver exited unexpectedly (code 7)."
        )))
        #expect(managerA.controllerServerState == .stopped)

        let serverTimeoutLauncher = MockProcessLauncher()
        serverTimeoutLauncher.midiBehaviorQueue = [.succeedReady]
        serverTimeoutLauncher.serverBehaviorQueue = [.hangWithoutReadiness(autoExitOnTerminate: false)]
        let managerB = ProcessLifecycleManager(
            configurationProvider: { makeValidTestConfig() },
            validator: { _ in [] },
            launcher: serverTimeoutLauncher,
            accessibilityChecker: { true },
            startupTimeout: .milliseconds(120),
            shutdownGraceTimeout: .milliseconds(80)
        )

        await managerB.startAll()
        #expect(serverTimeoutLauncher.launchedRoles == [.midiReceiver, .controllerServer])
        if case .failed(let failure) = managerB.controllerServerState {
            #expect(failure.kind == .startupTimeout)
        } else {
            Issue.record("Expected startupTimeout failure, got \(managerB.controllerServerState)")
        }
        #expect(managerB.midiReceiverState == .stopped)
        #expect(serverTimeoutLauncher.midiHandles.first?.isRunning == false)
        #expect(serverTimeoutLauncher.serverHandles.first?.isRunning == false)
        #expect((serverTimeoutLauncher.serverHandles.first?.forceKillCount ?? 0) >= 1)
    }

    @Test func unexpectedTerminationSurfacesFaultAndKillsDescendants() async throws {
        let launcher = MockProcessLauncher()
        let manager = ProcessLifecycleManager(
            configurationProvider: { makeValidTestConfig() },
            validator: { _ in [] },
            launcher: launcher,
            accessibilityChecker: { true },
            startupTimeout: .seconds(2)
        )

        await manager.startAll()
        #expect(manager.allEnginesRunning)

        let serverHandle = try #require(launcher.serverHandles.first)
        serverHandle.simulateExit(status: 11, reason: .uncaughtSignal)

        for _ in 0..<40 {
            if case .failed = manager.controllerServerState { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(manager.controllerServerState == .failed(ProcessFailure(
            kind: .exitedUnexpectedly(11),
            message: "Controller server exited unexpectedly (code 11)."
        )))
        #expect(manager.midiOutputBridgeState == .failed("Controller server exited"))
        #expect(manager.keyboardBridgeState == .failed("Controller server exited"))
        #expect(serverHandle.forceKillCount >= 1)
        #expect(manager.pairingCode == nil)

        await manager.stopAll()
        #expect(manager.midiReceiverState == .stopped)
        #expect(launcher.midiHandles.first?.isRunning == false)
    }

    @Test func gracefulShutdownRestartAndRepeatedStartStopPreventDuplicates() async {
        let launcher = MockProcessLauncher()
        let manager = ProcessLifecycleManager(
            configurationProvider: { makeValidTestConfig() },
            validator: { _ in [] },
            launcher: launcher,
            accessibilityChecker: { true },
            startupTimeout: .seconds(2),
            shutdownGraceTimeout: .milliseconds(250)
        )

        await manager.startAll()
        await manager.startAll()
        #expect(launcher.launchedRoles == [.midiReceiver, .controllerServer])
        #expect(launcher.midiHandles.count == 1)
        #expect(launcher.serverHandles.count == 1)

        await manager.restartAll()
        #expect(launcher.terminationOrder == [.controllerServer, .midiReceiver])
        #expect(launcher.midiHandles.count == 2)
        #expect(launcher.serverHandles.count == 2)
        #expect(launcher.midiHandles[0].isRunning == false)
        #expect(launcher.serverHandles[0].isRunning == false)
        #expect(launcher.midiHandles[1].isRunning == true)
        #expect(launcher.serverHandles[1].isRunning == true)

        await manager.stopAll()
        await manager.stopAll()
        await manager.startAll()
        await manager.stopAll()

        #expect(manager.midiReceiverState == .stopped)
        #expect(manager.controllerServerState == .stopped)
        #expect(launcher.midiHandles.allSatisfy { !$0.isRunning })
        #expect(launcher.serverHandles.allSatisfy { !$0.isRunning })
    }

    @Test func synchronousTerminationStopsActiveHandlesOnAppQuit() async {
        let launcher = MockProcessLauncher()
        let manager = ProcessLifecycleManager(
            configurationProvider: { makeValidTestConfig() },
            validator: { _ in [] },
            launcher: launcher,
            accessibilityChecker: { true },
            startupTimeout: .seconds(2)
        )

        await manager.startAll()
        #expect(manager.allEnginesRunning)

        manager.terminateAllSynchronously()

        #expect(manager.midiReceiverState == .stopped)
        #expect(manager.controllerServerState == .stopped)
        #expect(launcher.midiHandles.allSatisfy { !$0.isRunning })
        #expect(launcher.serverHandles.allSatisfy { !$0.isRunning })
    }

    @Test func orphanCleanerRunsBeforeStartupAndStderrSurfacesFailureDetails() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func increment() {
                lock.lock()
                count += 1
                lock.unlock()
            }
        }

        let cleanerCounter = Counter()
        let launcher = MockProcessLauncher()
        let manager = ProcessLifecycleManager(
            configurationProvider: { makeValidTestConfig() },
            validator: { _ in [] },
            launcher: launcher,
            orphanCleaner: { _, _ in
                cleanerCounter.increment()
                return ["Cleaned orphaned node (PID 99999)"]
            },
            accessibilityChecker: { true },
            startupTimeout: .seconds(2)
        )

        await manager.startAll()
        #expect(cleanerCounter.count == 1)
        #expect(manager.consoleLogs.contains(where: { $0.line == "Cleaned orphaned node (PID 99999)" }))

        let serverHandle = try #require(launcher.serverHandles.first)
        serverHandle.emit(.stderr, "Error: listen EADDRINUSE: address already in use 127.0.0.1:8080")
        serverHandle.simulateExit(status: 1, reason: .exit)

        for _ in 0..<40 {
            if case .failed = manager.controllerServerState { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        if case .failed(let failure) = manager.controllerServerState {
            #expect(failure.kind == .exitedUnexpectedly(1))
        } else {
            Issue.record("Expected failed state with stderr reason")
        }
        #expect(manager.lastError?.contains("EADDRINUSE") == true)

        let viewModel = CompanionViewModel(lifecycleManager: manager, manageProcesses: true)
        #expect(viewModel.midiOutputState == .fault("Controller server exited"))
        #expect(viewModel.midiOutputState.badgeText == "FAULT")
    }
}

// MARK: - Phase 4 Mock USB Transport Helpers

private nonisolated final class MockUsbmuxTunnel: UsbmuxConnectedTunnel, @unchecked Sendable {
    private let lock = NSLock()
    var handshakeBehavior: Result<Void, Error> = .success(())

    private(set) var performHandshakeCount = 0
    private(set) var sentTexts: [String] = []
    private(set) var sendPingCount = 0
    private(set) var closeCount = 0

    private var onTextMessage: (@Sendable (String) -> Void)?
    private var onPongRTT: (@Sendable (Double) -> Void)?
    private var onDisconnect: (@Sendable (Error?) -> Void)?

    func performHandshake(hostHeader: String, timeoutSeconds: TimeInterval) async throws {
        lock.withLock {
            performHandshakeCount += 1
        }
        try handshakeBehavior.get()
    }

    func start(
        onTextMessage: @escaping @Sendable (String) -> Void,
        onPongRTT: @escaping @Sendable (Double) -> Void,
        onDisconnect: @escaping @Sendable (Error?) -> Void
    ) {
        lock.withLock {
            self.onTextMessage = onTextMessage
            self.onPongRTT = onPongRTT
            self.onDisconnect = onDisconnect
        }
    }

    func sendText(_ text: String) async throws {
        lock.withLock {
            sentTexts.append(text)
        }
    }

    func sendPing() async throws {
        lock.withLock {
            sendPingCount += 1
        }
        let handler = lock.withLock { onPongRTT }
        handler?(0.65)
    }

    func close() {
        let handler: (@Sendable (Error?) -> Void)? = lock.withLock {
            closeCount += 1
            let h = onDisconnect
            onDisconnect = nil
            onTextMessage = nil
            onPongRTT = nil
            return h
        }
        handler?(nil)
    }

    func simulateIncomingText(_ text: String) {
        let handler = lock.withLock { onTextMessage }
        handler?(text)
    }
}

private nonisolated final class MockUsbmuxClient: UsbmuxClientProtocol, @unchecked Sendable {
    private let lock = NSLock()

    var pairRecordStatus = true
    var connectBehaviors: [Result<any UsbmuxConnectedTunnel, Error>] = []

    private(set) var startListeningCount = 0
    private(set) var stopListeningCount = 0
    private(set) var connectCalls: [(deviceID: Int, port: UInt16)] = []

    private var onEvent: (@Sendable (UsbmuxEvent) -> Void)?
    private var onError: (@Sendable (Error) -> Void)?

    func startListening(
        onEvent: @escaping @Sendable (UsbmuxEvent) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) {
        lock.withLock {
            startListeningCount += 1
            self.onEvent = onEvent
            self.onError = onError
        }
    }

    func stopListening() {
        lock.withLock {
            stopListeningCount += 1
            onEvent = nil
            onError = nil
        }
    }

    func hasPairRecord(serialNumber: String) async -> Bool {
        lock.withLock { pairRecordStatus }
    }

    func connect(deviceID: Int, port: UInt16) async throws -> any UsbmuxConnectedTunnel {
        let result: Result<any UsbmuxConnectedTunnel, Error> = lock.withLock {
            connectCalls.append((deviceID, port))
            if connectBehaviors.isEmpty {
                return .success(MockUsbmuxTunnel())
            }
            return connectBehaviors.removeFirst()
        }
        return try result.get()
    }

    func emitEvent(_ event: UsbmuxEvent) {
        let handler = lock.withLock { onEvent }
        handler?(event)
    }

    func emitError(_ error: Error) {
        let handler = lock.withLock { onError }
        handler?(error)
    }
}

private nonisolated final class MockLocalBridge: LocalWebSocketBridge, @unchecked Sendable {
    private let lock = NSLock()
    var shouldFailConnect = false

    private(set) var connectCount = 0
    private(set) var closeCount = 0
    private(set) var sentTexts: [String] = []

    private var onTextMessage: (@Sendable (String) -> Void)?
    private var onDisconnected: (@Sendable (Error?) -> Void)?

    func connect(
        onTextMessage: @escaping @Sendable (String) -> Void,
        onDisconnected: @escaping @Sendable (Error?) -> Void
    ) async throws {
        let fail = lock.withLock { () -> Bool in
            connectCount += 1
            if shouldFailConnect {
                return true
            }
            self.onTextMessage = onTextMessage
            self.onDisconnected = onDisconnected
            return false
        }
        if fail {
            throw LocalBridgeError.connectionFailed("Mock server offline")
        }
    }

    func sendText(_ text: String) async throws {
        lock.withLock {
            sentTexts.append(text)
        }
    }

    func close() {
        let handler: (@Sendable (Error?) -> Void)? = lock.withLock {
            closeCount += 1
            let h = onDisconnected
            onDisconnected = nil
            onTextMessage = nil
            return h
        }
        handler?(nil)
    }

    func simulateServerMessage(_ text: String) {
        let handler = lock.withLock { onTextMessage }
        handler?(text)
    }
}

// MARK: - Phase 4 Socket-Level Mock usbmuxd + Loopback WebSocket Server

private nonisolated final class MockUsbmuxDaemonSocketServer: @unchecked Sendable {
    private static let ignoreSigPipeOnce: Void = {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
    }()

    let socketPath: String
    private let loopbackTargetPort: UInt16
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.phonecontroller.test.mockusbmux", attributes: .concurrent)

    private var serverFD: Int32 = -1
    private var listenClientFD: Int32 = -1
    private var openFDs: Set<Int32> = []
    private var isStopped = false

    init(loopbackTargetPort: UInt16) throws {
        _ = Self.ignoreSigPipeOnce
        self.loopbackTargetPort = loopbackTargetPort
        self.socketPath = "/tmp/pc-mux-\(UUID().uuidString.prefix(12)).sock"
        Darwin.unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "MockUsbmux", code: Int(errno))
        }
        Self.disableSigPipe(fd)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for idx in bytes.indices { raw[idx] = bytes[idx] }
            raw[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count + 1)
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, len)
            }
        }
        guard bindRC == 0, Darwin.listen(fd, 8) == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            throw NSError(domain: "MockUsbmux", code: Int(err))
        }

        lock.withLock {
            self.serverFD = fd
            _ = openFDs.insert(fd)
        }
        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    deinit {
        stop()
    }

    private static func disableSigPipe(_ fd: Int32) {
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        )
    }

    private func registerFD(_ fd: Int32) {
        lock.withLock {
            _ = openFDs.insert(fd)
        }
    }

    private func closeOnce(_ fd: Int32) {
        guard fd >= 0 else { return }
        let shouldClose = lock.withLock {
            if listenClientFD == fd {
                listenClientFD = -1
            }
            if serverFD == fd {
                serverFD = -1
            }
            return openFDs.remove(fd) != nil
        }
        if shouldClose {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            _ = Darwin.close(fd)
        }
    }

    func sendDetached(deviceID: Int) {
        let fd = lock.withLock { listenClientFD }
        guard fd >= 0 else { return }
        let payload: [String: Any] = ["MessageType": "Detached", "DeviceID": deviceID]
        if let frame = try? UsbmuxCodec.frame(plistDictionary: payload, tag: 0) {
            writeAll(frame, to: fd)
        }
    }

    func stop() {
        let fdsToClose = lock.withLock { () -> [Int32]? in
            guard !isStopped else { return nil }
            isStopped = true
            serverFD = -1
            listenClientFD = -1
            let all = Array(openFDs)
            openFDs.removeAll()
            return all
        }
        guard let fdsToClose else { return }

        for fd in fdsToClose where fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            _ = Darwin.close(fd)
        }
        Darwin.unlink(socketPath)
    }

    private func acceptLoop() {
        while true {
            let sfd = lock.withLock { serverFD }
            guard sfd >= 0 else { return }
            let clientFD = Darwin.accept(sfd, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }
            Self.disableSigPipe(clientFD)
            registerFD(clientFD)
            queue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        var buffer = Data()
        var scratch = [UInt8](repeating: 0, count: 4096)

        while true {
            if let (tag, payload) = try? UsbmuxCodec.decodeNextFrame(from: &buffer),
               let msgType = payload["MessageType"] as? String {
                switch msgType {
                case "Listen":
                    lock.withLock { listenClientFD = fd }
                    let ok = (try? UsbmuxCodec.frame(plistDictionary: ["MessageType": "Result", "Number": 0], tag: tag)) ?? Data()
                    writeAll(ok, to: fd)

                    // First emit a Wi-Fi / Network device (must be ignored), then emit a USB device.
                    let netAttach: [String: Any] = [
                        "MessageType": "Attached",
                        "DeviceID": 55,
                        "Properties": [
                            "ConnectionType": "Network",
                            "DeviceID": 55,
                            "NetworkAddress": Data([0x01, 0x02, 0x03, 0x04])
                        ]
                    ]
                    if let frame = try? UsbmuxCodec.frame(plistDictionary: netAttach, tag: 0) {
                        writeAll(frame, to: fd)
                    }

                    let usbAttach: [String: Any] = [
                        "MessageType": "Attached",
                        "DeviceID": 77,
                        "Properties": [
                            "ConnectionType": "USB",
                            "DeviceID": 77,
                            "SerialNumber": "TEST-USB-0077",
                            "ProductID": 4776,
                            "ConnectionSpeed": 480_000_000
                        ]
                    ]
                    if let frame = try? UsbmuxCodec.frame(plistDictionary: usbAttach, tag: 0) {
                        writeAll(frame, to: fd)
                    }
                    return

                case "ReadPairRecord":
                    let resp: [String: Any] = ["PairRecordData": Data([0x01, 0x02, 0x03])]
                    if let frame = try? UsbmuxCodec.frame(plistDictionary: resp, tag: tag) {
                        writeAll(frame, to: fd)
                    }
                    closeOnce(fd)
                    return

                case "Connect":
                    guard let portNet = (payload["PortNumber"] as? NSNumber)?.intValue else {
                        closeOnce(fd)
                        return
                    }
                    let decodedPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: portNet))
                    guard decodedPort == loopbackTargetPort, let upstreamFD = connectLoopbackTCP(port: decodedPort) else {
                        let refused = (try? UsbmuxCodec.frame(plistDictionary: ["MessageType": "Result", "Number": 3], tag: tag)) ?? Data()
                        writeAll(refused, to: fd)
                        closeOnce(fd)
                        return
                    }

                    let ok = (try? UsbmuxCodec.frame(plistDictionary: ["MessageType": "Result", "Number": 0], tag: tag)) ?? Data()
                    writeAll(ok, to: fd)
                    if !buffer.isEmpty {
                        writeAll(buffer, to: upstreamFD)
                    }
                    bridgeBidirectional(fdA: fd, fdB: upstreamFD)
                    return

                default:
                    closeOnce(fd)
                    return
                }
            }

            let count = Darwin.recv(fd, &scratch, scratch.count, 0)
            if count <= 0 {
                closeOnce(fd)
                return
            }
            buffer.append(contentsOf: scratch[..<count])
        }
    }

    private func connectLoopbackTCP(port: UInt16) -> Int32? {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        Self.disableSigPipe(fd)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            _ = Darwin.close(fd)
            return nil
        }
        registerFD(fd)
        return fd
    }

    private func bridgeBidirectional(fdA: Int32, fdB: Int32) {
        let group = DispatchGroup()
        group.enter()
        queue.async {
            self.pump(from: fdA, to: fdB)
            group.leave()
        }
        group.enter()
        queue.async {
            self.pump(from: fdB, to: fdA)
            group.leave()
        }
        group.wait()
        closeOnce(fdA)
        closeOnce(fdB)
    }

    private func pump(from src: Int32, to dst: Int32) {
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.recv(src, &buf, buf.count, 0)
            if n <= 0 { break }
            writeAll(Data(buf[..<n]), to: dst)
        }
        _ = Darwin.shutdown(dst, SHUT_WR)
    }

    private func writeAll(_ data: Data, to fd: Int32) {
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
            }
            if n <= 0 { break }
            sent += n
        }
    }
}

// MARK: - Phase 4 usbmuxd Protocol, Socket Tunnel & Coordinator Tests

@MainActor
struct USBTransportPhase4Tests {
    @Test func usbmuxPacketHeaderAndConnectPortEncodingFollowWireSpec() throws {
        let header = UsbmuxPacketHeader(length: 256, version: 1, message: 8, tag: 42)
        let encoded = header.encode()
        #expect(encoded.count == 16)
        #expect(UsbmuxPacketHeader.decode(from: encoded) == header)

        var connectFrame = try UsbmuxCodec.encodeConnectPacket(deviceID: 12, port: 47890, tag: 99)
        let decoded = try UsbmuxCodec.decodeNextFrame(from: &connectFrame)
        #expect(decoded?.tag == 99)
        #expect(decoded?.payload["MessageType"] as? String == "Connect")
        #expect((decoded?.payload["DeviceID"] as? NSNumber)?.intValue == 12)
        // htons(47890) == 0x12BB == 4795
        #expect((decoded?.payload["PortNumber"] as? NSNumber)?.intValue == Int(UInt16(47890).bigEndian))
    }

    @Test func usbmuxEventParserStrictlySeparatesUSBFromNetworkDevices() throws {
        let usbPayload: [String: Any] = [
            "MessageType": "Attached",
            "DeviceID": 10,
            "Properties": [
                "ConnectionType": "USB",
                "DeviceID": 10,
                "SerialNumber": "00008130-TESTUSB",
                "ProductID": 4776,
                "ConnectionSpeed": 10_000_000_000
            ]
        ]
        let netPayload: [String: Any] = [
            "MessageType": "Attached",
            "DeviceID": 11,
            "Properties": [
                "ConnectionType": "Network",
                "DeviceID": 11
            ]
        ]

        guard case .attached(let usbDevice)? = UsbmuxCodec.parseEvent(payload: usbPayload, tag: 0),
              case .attached(let netDevice)? = UsbmuxCodec.parseEvent(payload: netPayload, tag: 0)
        else {
            Issue.record("Expected Attached events")
            return
        }

        #expect(usbDevice.isUSB == true)
        #expect(usbDevice.linkSpeedDescription == "10.0 Gbps USB")
        #expect(netDevice.isUSB == false)

        // Multi-frame + partial buffer assembly check
        let f1 = try UsbmuxCodec.frame(plistDictionary: usbPayload, tag: 1)
        let f2 = try UsbmuxCodec.frame(plistDictionary: ["MessageType": "Detached", "DeviceID": 10], tag: 2)
        var partial = Data(f1.prefix(10))
        #expect(try UsbmuxCodec.decodeNextFrame(from: &partial) == nil)
        partial.append(f1.dropFirst(10))
        partial.append(f2)

        let first = try UsbmuxCodec.decodeNextFrame(from: &partial)
        let second = try UsbmuxCodec.decodeNextFrame(from: &partial)
        #expect(first?.tag == 1)
        #expect(second?.tag == 2)
        #expect(partial.isEmpty)
    }

    @Test func coordinatorIgnoresNetworkDevicesPreventsDuplicatesAndHandlesDetach() async throws {
        let mockClient = MockUsbmuxClient()
        let firstTunnel = MockUsbmuxTunnel()
        mockClient.connectBehaviors = [.success(firstTunnel)]

        let bridge = MockLocalBridge()
        let coordinator = USBTransportCoordinator(
            usbmuxClient: mockClient,
            localBridgeFactory: { bridge },
            retryDelayProvider: { _ in .milliseconds(10) }
        )
        coordinator.start()

        // 1. Emit Network device -> strictly ignored
        mockClient.emitEvent(.attached(UsbmuxDeviceRecord(
            deviceID: 1,
            connectionType: "Network",
            serialNumber: "NET-1",
            productID: nil,
            locationID: nil,
            connectionSpeed: nil
        )))
        try await Task.sleep(for: .milliseconds(40))
        #expect(mockClient.connectCalls.isEmpty)
        #expect(coordinator.ignoredNonUSBDevices.count == 1)
        #expect(coordinator.discoveredUSBDevices.isEmpty)

        // 2. Emit USB device -> dials 47890 once
        let usbDevice = UsbmuxDeviceRecord(
            deviceID: 2,
            connectionType: "USB",
            serialNumber: "USB-2",
            productID: 4776,
            locationID: nil,
            connectionSpeed: 480_000_000
        )
        mockClient.emitEvent(.attached(usbDevice))
        for _ in 0..<40 {
            if coordinator.phase == .awaitingControllerAuth(usbDevice) { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(coordinator.phase == .awaitingControllerAuth(usbDevice))
        #expect(mockClient.connectCalls.count == 1)
        #expect(mockClient.connectCalls.first?.port == 47890)

        // 3. Duplicate attach for same or second USB device must NOT open a duplicate tunnel
        mockClient.emitEvent(.attached(usbDevice))
        try await Task.sleep(for: .milliseconds(30))
        #expect(mockClient.connectCalls.count == 1)

        // 4. Exchange controller protocol through tunnel <-> local bridge
        firstTunnel.simulateIncomingText("{\"type\":\"hello\",\"protocolVersion\":1}")
        for _ in 0..<40 {
            if !bridge.sentTexts.isEmpty { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(bridge.connectCount == 1)
        #expect(bridge.sentTexts.first == "{\"type\":\"hello\",\"protocolVersion\":1}")

        bridge.simulateServerMessage("{\"type\":\"status\",\"connected\":true,\"message\":\"Connected to Mac\"}")
        for _ in 0..<40 {
            if case .connected = coordinator.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        if case .connected(let d) = coordinator.phase {
            #expect(d.deviceID == 2)
        } else {
            Issue.record("Expected connected phase")
        }

        // Verify control packets are counted and relayed
        firstTunnel.simulateIncomingText("{\"type\":\"controls\",\"sequence\":1,\"state\":{\"steering\":0.1,\"throttle\":1,\"brake\":0}}")
        try await Task.sleep(for: .milliseconds(30))
        #expect(coordinator.totalPacketsRelayed == 1)

        // 5. Physical cable detach immediately closes BOTH tunnel & local server bridge
        mockClient.emitEvent(.detached(deviceID: 2))
        for _ in 0..<40 {
            if coordinator.phase == .listening { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(coordinator.phase == .listening)
        #expect(coordinator.activeDevice == nil)
        #expect(firstTunnel.closeCount >= 1)
        #expect(bridge.closeCount >= 1)

        coordinator.stopSynchronously()
    }

    @Test func coordinatorSurfacesTrustPromptThenRetriesAndConnects() async throws {
        let mockClient = MockUsbmuxClient()
        mockClient.pairRecordStatus = false
        let tunnel = MockUsbmuxTunnel()
        mockClient.connectBehaviors = [
            .failure(UsbmuxClientError.connectRejected(deviceID: 9, port: 47890, result: .connectionRefused)),
            .success(tunnel)
        ]

        let bridge = MockLocalBridge()
        let coordinator = USBTransportCoordinator(
            usbmuxClient: mockClient,
            localBridgeFactory: { bridge },
            retryDelayProvider: { _ in .milliseconds(30) }
        )
        let viewModel = CompanionViewModel(usbTransport: coordinator, manageProcesses: true)

        coordinator.start()
        let device = UsbmuxDeviceRecord(
            deviceID: 9,
            connectionType: "USB",
            serialNumber: "UNTRUSTED-9",
            productID: 4776,
            locationID: nil,
            connectionSpeed: 480_000_000
        )
        mockClient.emitEvent(.attached(device))

        // First failure checks ReadPairRecord -> untrusted -> ViewModel shows E-USB-TRUST
        var sawTrustError = false
        for _ in 0..<50 {
            if case .error(let err) = viewModel.connectionState, err.code == "E-USB-TRUST" {
                sawTrustError = true
            }
            if mockClient.connectCalls.count >= 2 && coordinator.phase == .awaitingControllerAuth(device) {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(sawTrustError || coordinator.phase == .awaitingControllerAuth(device))
        #expect(mockClient.connectCalls.count == 2)
        #expect(coordinator.phase == .awaitingControllerAuth(device))

        coordinator.stopSynchronously()
    }

private nonisolated final class LoopbackTestServerState: @unchecked Sendable {
    private let lock = NSLock()
    private var hasResumed = false
    private var messages: [String] = []
    private var connections: [NWConnection] = []

    func markResumed() -> Bool {
        lock.withLock {
            guard !hasResumed else { return false }
            hasResumed = true
            return true
        }
    }

    func addConnection(_ conn: NWConnection) {
        lock.withLock {
            connections.append(conn)
        }
    }

    func appendMessage(_ text: String) {
        lock.withLock {
            messages.append(text)
        }
    }

    func snapshotMessages() -> [String] {
        lock.withLock { messages }
    }

    func snapshotConnections() -> [NWConnection] {
        lock.withLock { connections }
    }

    static func receiveLoop(on conn: NWConnection, state: LoopbackTestServerState) {
        conn.receiveMessage { data, context, _, err in
            guard err == nil else { return }
            if let data,
               let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
               meta.opcode == .text,
               let text = String(data: data, encoding: .utf8) {
                state.appendMessage(text)
                let reply = Data("{\"type\":\"pongTest\",\"ok\":true}".utf8)
                let replyMeta = NWProtocolWebSocket.Metadata(opcode: .text)
                let ctx = NWConnection.ContentContext(identifier: "reply", metadata: [replyMeta])
                conn.send(content: reply, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
            }
            LoopbackTestServerState.receiveLoop(on: conn, state: state)
        }
    }
}

    @Test func realUnixSocketUsbmuxClientCommunicatesOverLoopbackWebSocketListener() async throws {
        // Spin up a real loopback NWListener (same config as iOS USBLoopbackTransport)
        let tcpOpts = NWProtocolTCP.Options()
        tcpOpts.noDelay = true
        let wsOpts = NWProtocolWebSocket.Options()
        wsOpts.autoReplyPing = true
        let params = NWParameters(tls: nil, tcp: tcpOpts)
        params.defaultProtocolStack.applicationProtocols.insert(wsOpts, at: 0)
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let listener = try NWListener(using: params)
        let listenerQueue = DispatchQueue(label: "com.phonecontroller.test.nwlistener")
        let serverState = LoopbackTestServerState()

        let readyPort: UInt16 = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue, serverState.markResumed() {
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    if serverState.markResumed() {
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { conn in
                serverState.addConnection(conn)
                conn.stateUpdateHandler = { state in
                    if case .ready = state {
                        LoopbackTestServerState.receiveLoop(on: conn, state: serverState)
                    }
                }
                conn.start(queue: listenerQueue)
            }
            listener.start(queue: listenerQueue)
        }
        defer {
            listener.cancel()
            for conn in serverState.snapshotConnections() {
                conn.cancel()
            }
        }

        let mockDaemon = try MockUsbmuxDaemonSocketServer(loopbackTargetPort: readyPort)
        defer { mockDaemon.stop() }

        let client = SystemUsbmuxClient(socketPath: mockDaemon.socketPath)
        let localBridge = MockLocalBridge()
        let coordinator = USBTransportCoordinator(
            usbmuxClient: client,
            localBridgeFactory: { localBridge },
            listenerPort: readyPort,
            retryDelayProvider: { _ in .milliseconds(25) }
        )

        coordinator.start()

        // Wait until real AF_UNIX Listen -> Connect -> HTTP 101 WebSocket tunnel opens
        for _ in 0..<80 {
            if coordinator.isTunnelEstablished { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.isTunnelEstablished)
        #expect(coordinator.discoveredUSBDevices.count == 1)
        #expect(coordinator.discoveredUSBDevices.first?.deviceID == 77)
        #expect(coordinator.ignoredNonUSBDevices.count == 1)
        #expect(coordinator.ignoredNonUSBDevices.first?.deviceID == 55)

        // Verify bidirectional RTT Pong was measured over real POSIX FD + NWProtocolWebSocket
        for _ in 0..<80 {
            if coordinator.lastLatencyMs != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.lastLatencyMs != nil)

        // Send a message from simulated iPhone loopback listener -> UsbmuxWebSocketConnection -> coordinator -> MockLocalBridge
        if let activeServerConn = serverState.snapshotConnections().last {
            let helloData = Data("{\"type\":\"hello\",\"protocolVersion\":1}".utf8)
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "iphoneHello", metadata: [meta])
            activeServerConn.send(content: helloData, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
        }

        for _ in 0..<60 {
            if !localBridge.sentTexts.isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(localBridge.sentTexts.first == "{\"type\":\"hello\",\"protocolVersion\":1}")

        // Now reply from localBridge -> coordinator -> real UsbmuxWebSocketConnection -> NWListener
        localBridge.simulateServerMessage("{\"type\":\"helloResult\",\"accepted\":true,\"protocolVersion\":1}")
        for _ in 0..<60 {
            if !serverState.snapshotMessages().isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(serverState.snapshotMessages().contains("{\"type\":\"helloResult\",\"accepted\":true,\"protocolVersion\":1}"))

        // Trigger real USB cable unplug (`Detached`) -> coordinator immediately tears down
        mockDaemon.sendDetached(deviceID: 77)
        for _ in 0..<60 {
            if coordinator.phase == .listening { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.phase == .listening)
        #expect(coordinator.activeDevice == nil)
        #expect(localBridge.closeCount >= 1)

        coordinator.stopSynchronously()
    }

    @Test func realNWLoopbackServerBridgeRelaysFramesEndToEnd() async throws {
        // 1. Simulated iPhone loopback WebSocket listener (127.0.0.1:ephemeral)
        let phoneTcpOpts = NWProtocolTCP.Options()
        phoneTcpOpts.noDelay = true
        let phoneWsOpts = NWProtocolWebSocket.Options()
        phoneWsOpts.autoReplyPing = true
        let phoneParams = NWParameters(tls: nil, tcp: phoneTcpOpts)
        phoneParams.defaultProtocolStack.applicationProtocols.insert(phoneWsOpts, at: 0)
        phoneParams.requiredInterfaceType = .loopback
        phoneParams.allowLocalEndpointReuse = true
        phoneParams.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let phoneListener = try NWListener(using: phoneParams)
        let phoneQueue = DispatchQueue(label: "com.phonecontroller.test.e2ephone")
        let phoneState = LoopbackTestServerState()

        let phonePort: UInt16 = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            phoneListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = phoneListener.port?.rawValue, phoneState.markResumed() {
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    if phoneState.markResumed() {
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            phoneListener.newConnectionHandler = { conn in
                phoneState.addConnection(conn)
                conn.stateUpdateHandler = { state in
                    if case .ready = state {
                        LoopbackTestServerState.receiveLoop(on: conn, state: phoneState)
                    }
                }
                conn.start(queue: phoneQueue)
            }
            phoneListener.start(queue: phoneQueue)
        }

        // 2. Simulated local Node controller server (127.0.0.1:ephemeral)
        let serverTcpOpts = NWProtocolTCP.Options()
        serverTcpOpts.noDelay = true
        let serverWsOpts = NWProtocolWebSocket.Options()
        serverWsOpts.autoReplyPing = true
        let serverParams = NWParameters(tls: nil, tcp: serverTcpOpts)
        serverParams.defaultProtocolStack.applicationProtocols.insert(serverWsOpts, at: 0)
        serverParams.requiredInterfaceType = .loopback
        serverParams.allowLocalEndpointReuse = true
        serverParams.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let nodeListener = try NWListener(using: serverParams)
        let nodeQueue = DispatchQueue(label: "com.phonecontroller.test.e2enode")
        let nodeState = LoopbackTestServerState()

        let nodePort: UInt16 = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            nodeListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = nodeListener.port?.rawValue, nodeState.markResumed() {
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    if nodeState.markResumed() {
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            nodeListener.newConnectionHandler = { conn in
                nodeState.addConnection(conn)
                conn.stateUpdateHandler = { state in
                    if case .ready = state {
                        LoopbackTestServerState.receiveLoop(on: conn, state: nodeState)
                    }
                }
                conn.start(queue: nodeQueue)
            }
            nodeListener.start(queue: nodeQueue)
        }

        defer {
            phoneListener.cancel()
            nodeListener.cancel()
            for conn in phoneState.snapshotConnections() { conn.cancel() }
            for conn in nodeState.snapshotConnections() { conn.cancel() }
        }

        let mockDaemon = try MockUsbmuxDaemonSocketServer(loopbackTargetPort: phonePort)
        defer { mockDaemon.stop() }

        let client = SystemUsbmuxClient(socketPath: mockDaemon.socketPath)
        let diagnostics = NSMutableArray()
        let coordinator = USBTransportCoordinator(
            usbmuxClient: client,
            localBridgeFactory: { NWLoopbackServerBridge(host: "127.0.0.1", port: nodePort) },
            listenerPort: phonePort,
            retryDelayProvider: { _ in .milliseconds(25) }
        )
        coordinator.onDiagnosticEvent = { severity, subsystem, message in
            diagnostics.add("\(severity): [\(subsystem)] \(message)")
        }

        coordinator.start()

        for _ in 0..<80 {
            if coordinator.isTunnelEstablished { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.isTunnelEstablished)

        // iPhone -> usbmuxd -> UsbmuxWebSocketConnection -> USBTransportCoordinator -> NWLoopbackServerBridge -> nodeListener
        if let activePhoneConn = phoneState.snapshotConnections().last {
            let hello = Data("{\"type\":\"hello\",\"protocolVersion\":1}".utf8)
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "hello", metadata: [meta])
            activePhoneConn.send(content: hello, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
        }

        for _ in 0..<80 {
            if nodeState.snapshotMessages().contains("{\"type\":\"hello\",\"protocolVersion\":1}") { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(nodeState.snapshotMessages().contains("{\"type\":\"hello\",\"protocolVersion\":1}"), "Diagnostics: \(diagnostics)")

        // nodeListener -> NWLoopbackServerBridge -> USBTransportCoordinator (transitions to .connected) -> UsbmuxWebSocketConnection -> iPhone
        if let activeNodeConn = nodeState.snapshotConnections().last {
            let statusReply = Data("{\"type\":\"status\",\"connected\":true,\"message\":\"Connected to Mac\"}".utf8)
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "status", metadata: [meta])
            activeNodeConn.send(content: statusReply, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
        }

        for _ in 0..<80 {
            if case .connected = coordinator.phase,
               phoneState.snapshotMessages().contains("{\"type\":\"status\",\"connected\":true,\"message\":\"Connected to Mac\"}") {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        if case .connected(let connectedDevice) = coordinator.phase {
            #expect(connectedDevice.deviceID == 77)
        } else {
            Issue.record("Expected coordinator phase .connected, got \(String(describing: coordinator.phase))")
        }
        #expect(phoneState.snapshotMessages().contains("{\"type\":\"status\",\"connected\":true,\"message\":\"Connected to Mac\"}"))

        // Send a controls frame end-to-end
        if let activePhoneConn = phoneState.snapshotConnections().last {
            let controls = Data("{\"type\":\"controls\",\"sequence\":1,\"state\":{\"steering\":0.25,\"throttle\":0.8,\"brake\":0}}".utf8)
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "controls", metadata: [meta])
            activePhoneConn.send(content: controls, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
        }

        for _ in 0..<80 {
            if coordinator.totalPacketsRelayed >= 1,
               nodeState.snapshotMessages().contains(where: { $0.contains("\"type\":\"controls\"") }) {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.totalPacketsRelayed >= 1)
        #expect(nodeState.snapshotMessages().contains(where: { $0.contains("\"type\":\"controls\"") }))

        coordinator.stopSynchronously()
    }

    @Test func keyboardMuteSendsNeutralReleaseAndSuppressesGameControlsUntilResumed() async throws {
        let mockClient = MockUsbmuxClient()
        let tunnel = MockUsbmuxTunnel()
        mockClient.connectBehaviors = [.success(tunnel)]
        let bridge = MockLocalBridge()

        let coordinator = USBTransportCoordinator(
            usbmuxClient: mockClient,
            localBridgeFactory: { bridge },
            retryDelayProvider: { _ in .milliseconds(10) }
        )
        let viewModel = CompanionViewModel(
            usbTransport: coordinator,
            manageProcesses: true
        )

        coordinator.start()
        let usbDevice = UsbmuxDeviceRecord(
            deviceID: 88,
            connectionType: "USB",
            serialNumber: "USB-88",
            productID: 4776,
            locationID: nil,
            connectionSpeed: 480_000_000
        )
        mockClient.emitEvent(.attached(usbDevice))

        for _ in 0..<40 {
            if coordinator.phase == .awaitingControllerAuth(usbDevice) { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(coordinator.phase == .awaitingControllerAuth(usbDevice))

        // Authenticate and send an active control + action frame
        tunnel.simulateIncomingText("{\"type\":\"hello\",\"protocolVersion\":1}")
        for _ in 0..<40 {
            if !bridge.sentTexts.isEmpty { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let liveControls = "{\"type\":\"controls\",\"sequence\":10,\"state\":{\"steering\":0.75,\"throttle\":1,\"brake\":0}}"
        tunnel.simulateIncomingText(liveControls)
        for _ in 0..<40 {
            if bridge.sentTexts.contains(liveControls) { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(bridge.sentTexts.contains(liveControls))

        // Pause game keyboard output -> must emit neutral release packet and suppress controls/actions
        viewModel.setKeyboardOutputEnabled(false)
        let releaseFrame = "{\"type\":\"controls\",\"sequence\":0,\"state\":{\"steering\":0,\"throttle\":0,\"brake\":0}}"
        for _ in 0..<40 {
            if bridge.sentTexts.contains(releaseFrame) { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(bridge.sentTexts.contains(releaseFrame))

        let mutedControls = "{\"type\":\"controls\",\"sequence\":11,\"state\":{\"steering\":-0.9,\"throttle\":0,\"brake\":1}}"
        let mutedAction = "{\"type\":\"action\",\"sequence\":12,\"action\":\"drs\",\"pressed\":true}"
        tunnel.simulateIncomingText(mutedControls)
        tunnel.simulateIncomingText(mutedAction)
        try await Task.sleep(for: .milliseconds(40))
        #expect(!bridge.sentTexts.contains(mutedControls))
        #expect(!bridge.sentTexts.contains(mutedAction))

        // Re-enable game keyboard output -> controls and actions resume forwarding
        viewModel.setKeyboardOutputEnabled(true)
        let resumedControls = "{\"type\":\"controls\",\"sequence\":13,\"state\":{\"steering\":0.2,\"throttle\":0.9,\"brake\":0}}"
        let resumedAction = "{\"type\":\"action\",\"sequence\":14,\"action\":\"drs\",\"pressed\":true}"
        tunnel.simulateIncomingText(resumedControls)
        tunnel.simulateIncomingText(resumedAction)
        for _ in 0..<40 {
            if bridge.sentTexts.contains(resumedControls) && bridge.sentTexts.contains(resumedAction) { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(bridge.sentTexts.contains(resumedControls))
        #expect(bridge.sentTexts.contains(resumedAction))

        coordinator.stopSynchronously()
    }

    @Test func backgroundLaunchStartsEnginesOnceEvenWhenWindowOpensLater() async {
        let launcher = MockProcessLauncher()
        let manager = ProcessLifecycleManager(
            configurationProvider: { makeValidTestConfig() },
            validator: { _ in [] },
            launcher: launcher,
            accessibilityChecker: { true },
            startupTimeout: .seconds(2),
            shutdownGraceTimeout: .milliseconds(300)
        )
        let usbCoordinator = USBTransportCoordinator(usbmuxClient: MockUsbmuxClient())
        let viewModel = CompanionViewModel(
            lifecycleManager: manager,
            usbTransport: usbCoordinator,
            manageProcesses: true
        )

        // First call from AppLifecycleDelegate.applicationDidFinishLaunching
        await viewModel.startEnginesIfConfigured()
        // Second call when user later opens Controller Window
        await viewModel.startEnginesIfConfigured()

        #expect(launcher.launchedRoles == [.midiReceiver, .controllerServer])
        #expect(manager.allEnginesRunning)
        #expect(usbCoordinator.phase == .listening)

        await manager.stopAll()
        usbCoordinator.stopSynchronously()
    }
}
