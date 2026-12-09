import Darwin
import Foundation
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

    private var onExit: (@Sendable (ProcessExitStatus) -> Void)?

    init(
        pid: Int32,
        autoExitOnTerminate: Bool = true,
        onExit: (@Sendable (ProcessExitStatus) -> Void)? = nil
    ) {
        self.processIdentifier = pid
        self.autoExitOnTerminate = autoExitOnTerminate
        self.onExit = onExit
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isRunning
    }

    func setOnExit(_ handler: @escaping @Sendable (ProcessExitStatus) -> Void) {
        lock.lock()
        onExit = handler
        lock.unlock()
    }

    func terminate() {
        lock.lock()
        terminateCount += 1
        let shouldExit = _isRunning && autoExitOnTerminate
        lock.unlock()

        if shouldExit {
            simulateExit(status: 0, reason: .exit)
        }
    }

    func forceKill() {
        lock.lock()
        forceKillCount += 1
        let shouldExit = _isRunning
        lock.unlock()

        if shouldExit {
            simulateExit(status: SIGKILL, reason: .uncaughtSignal)
        }
    }

    func waitUntilExit() {}

    func simulateExit(status: Int32, reason: Process.TerminationReason = .exit) {
        lock.lock()
        guard _isRunning else {
            lock.unlock()
            return
        }
        _isRunning = false
        let handler = onExit
        lock.unlock()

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

        lock.lock()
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
        lock.unlock()

        if case .throwOnLaunch(let message) = behavior {
            throw NSError(domain: "MockLaunch", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }

        let autoExit: Bool
        if case .hangWithoutReadiness(let auto) = behavior {
            autoExit = auto
        } else {
            autoExit = true
        }

        let handle = MockProcessHandle(pid: pid, autoExitOnTerminate: autoExit) { [weak self] exitStatus in
            if exitStatus.status == 0 {
                self?.lock.lock()
                self?.terminationOrder.append(role)
                self?.lock.unlock()
            }
            onExit(exitStatus)
        }

        lock.lock()
        if role == .midiReceiver {
            midiHandles.append(handle)
        } else {
            serverHandles.append(handle)
        }
        lock.unlock()

        switch behavior {
        case .succeedReady:
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(15)) {
                guard handle.isRunning else { return }
                if role == .midiReceiver {
                    onLine(.stdout, "Created virtual MIDI destination: \"PhoneController PoC In\"")
                    onLine(.stdout, "Listening for CoreMIDI events...")
                } else {
                    onLine(.stdout, "Server listening on ws://0.0.0.0:8080")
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
        #expect(manager.websocketListenEndpoint == "ws://0.0.0.0:8080")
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
        // Case A: MIDI receiver exits during startup -> server is never launched.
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

        // Case B: Controller server times out -> rolls back already-running MIDI receiver.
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

        // Wait briefly for Task { @MainActor } callback delivery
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

        // First start + redundant duplicate start must NOT launch extra processes
        await manager.startAll()
        await manager.startAll()
        #expect(launcher.launchedRoles == [.midiReceiver, .controllerServer])
        #expect(launcher.midiHandles.count == 1)
        #expect(launcher.serverHandles.count == 1)

        // Restart stops server first, then MIDI receiver, and spawns clean new PIDs
        await manager.restartAll()
        #expect(launcher.terminationOrder == [.controllerServer, .midiReceiver])
        #expect(launcher.midiHandles.count == 2)
        #expect(launcher.serverHandles.count == 2)
        #expect(launcher.midiHandles[0].isRunning == false)
        #expect(launcher.serverHandles[0].isRunning == false)
        #expect(launcher.midiHandles[1].isRunning == true)
        #expect(launcher.serverHandles[1].isRunning == true)

        // Repeated start/stop cycles remain clean with zero active handles afterward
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
}

// MARK: - Real Bundled Runtime Integration Tests (Serialized on port 8080)

@Suite(.serialized)
@MainActor
struct ProcessLifecycleIntegrationTests {
    private func waitUntilDead(_ pids: [Int32], timeout: Duration = .seconds(3)) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            let anyAlive = pids.contains { pid in
                pid > 0 && Darwin.kill(pid, 0) == 0
            }
            if !anyAlive {
                return true
            }
            try? await clock.sleep(for: .milliseconds(30))
        }
        return !pids.contains { $0 > 0 && Darwin.kill($0, 0) == 0 }
    }

    @Test func bundledRuntimeStartsRestartsStopsAndLeavesZeroOrphans() async throws {
        let config = RuntimeLocator.bundled(in: .main)
        let issues = RuntimeLocator.validate(config)
        #expect(issues.isEmpty, "Bundled runtime validation issues: \(issues)")

        let manager = ProcessLifecycleManager(
            configurationProvider: { config },
            validator: { RuntimeLocator.validate($0) },
            launcher: SystemProcessLauncher(),
            startupTimeout: .seconds(6),
            shutdownGraceTimeout: .seconds(2)
        )

        // Cycle 1: Start & duplicate start guard
        await manager.startAll()
        #expect(manager.allEnginesRunning)
        #expect(manager.pairingCode?.count == 6)
        #expect(manager.midiOutputBridgeState == .ready)

        guard case .running(let midiPID1) = manager.midiReceiverState,
              case .running(let serverPID1) = manager.controllerServerState else {
            Issue.record("Expected running PIDs for both engines")
            await manager.stopAll()
            return
        }

        let children1 = ProcessTreeCleaner.directChildPIDs(of: serverPID1)
        #expect(children1.count >= 2, "Expected keyboard-bridge and mac-midi-output children, got \(children1)")
        #expect(manager.currentTrackedServerDescendantPIDs.count >= 2)

        await manager.startAll()
        if case .running(let serverPIDAfterDup) = manager.controllerServerState {
            #expect(serverPIDAfterDup == serverPID1)
        }

        // Restart: new PIDs spawned, all prior PIDs & descendants dead
        await manager.restartAll()
        #expect(manager.allEnginesRunning)
        let deadCycle1 = await waitUntilDead([midiPID1, serverPID1] + children1)
        #expect(deadCycle1)

        guard case .running(let midiPID2) = manager.midiReceiverState,
              case .running(let serverPID2) = manager.controllerServerState else {
            Issue.record("Expected running PIDs after restart")
            await manager.stopAll()
            return
        }
        #expect(midiPID2 != midiPID1)
        #expect(serverPID2 != serverPID1)

        let children2 = ProcessTreeCleaner.directChildPIDs(of: serverPID2)
        #expect(children2.count >= 2)

        // Graceful stop -> zero lingering processes
        await manager.stopAll()
        let deadCycle2 = await waitUntilDead([midiPID2, serverPID2] + children2)
        #expect(deadCycle2)
        #expect(!manager.hasAnyActiveProcess)
    }

    @Test func bundledServerSigkillCleansUpChildBridgesWithoutOrphans() async throws {
        let config = RuntimeLocator.bundled(in: .main)
        let manager = ProcessLifecycleManager(
            configurationProvider: { config },
            validator: { RuntimeLocator.validate($0) },
            launcher: SystemProcessLauncher(),
            startupTimeout: .seconds(6),
            shutdownGraceTimeout: .seconds(2)
        )

        await manager.startAll()
        #expect(manager.allEnginesRunning)

        guard case .running(let midiPID) = manager.midiReceiverState,
              case .running(let serverPID) = manager.controllerServerState else {
            Issue.record("Expected running processes")
            await manager.stopAll()
            return
        }

        let trackedChildren = ProcessTreeCleaner.directChildPIDs(of: serverPID)
        #expect(trackedChildren.count >= 2)

        // Simulate abrupt crash (SIGKILL) of Node server so Node cannot run its own cleanup.
        _ = Darwin.kill(serverPID, SIGKILL)

        for _ in 0..<80 {
            if case .failed = manager.controllerServerState { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        if case .failed(let failure) = manager.controllerServerState {
            #expect(failure.kind == .exitedUnexpectedly(SIGKILL))
        } else {
            Issue.record("Expected server crash detection, got \(manager.controllerServerState)")
        }

        // Verify trackedDescendants cleanup killed keyboard-bridge and mac-midi-output too!
        let childrenCleaned = await waitUntilDead([serverPID] + trackedChildren)
        #expect(childrenCleaned, "Orphaned child bridges survived SIGKILL of server")

        await manager.stopAll()
        let receiverCleaned = await waitUntilDead([midiPID])
        #expect(receiverCleaned)
    }
}
