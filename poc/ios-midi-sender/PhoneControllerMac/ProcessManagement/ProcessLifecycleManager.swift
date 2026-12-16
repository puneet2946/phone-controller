import Foundation
import Observation

/// Coordinates deterministic startup, stdout/stderr capture, health/readiness tracking,
/// unexpected exit recovery, and orphan-free shutdown for PhoneControllerMac's processing engines.
///
/// Architecture:
/// 1. `mac-midi-receiver` starts first so its CoreMIDI client & source discovery listener are active.
/// 2. Node.js controller server starts second, and owns `mac-midi-output` + `keyboard-bridge` over stdin/stdout JSON.
/// 3. Shutdown reverses the order (`Node server` -> waits for its child bridges -> `mac-midi-receiver`).
@MainActor
@Observable
final class ProcessLifecycleManager {
    private static let maxConsoleLines = 300

    var midiReceiverState: ProcessRunState = .stopped
    var controllerServerState: ProcessRunState = .stopped

    var midiOutputBridgeState: DependencyBridgeState = .idle
    var keyboardBridgeState: DependencyBridgeState = .idle

    var pairingCode: String?
    var websocketListenEndpoint: String?
    var midiTelemetrySummary: String?
    var accessibilityTrusted: Bool
    var isTransitioning: Bool = false
    var lastError: String?
    var consoleLogs: [ProcessLogEntry] = []

    var onDiagnosticEvent: ((DiagnosticSeverity, String, String) -> Void)?

    private let configurationProvider: @Sendable () -> RuntimeConfiguration
    private let validator: @Sendable (RuntimeConfiguration) -> [RuntimeArtifactIssue]
    private let launcher: any ProcessLaunching
    private let orphanCleaner: (@Sendable (RuntimeConfiguration, Set<pid_t>) -> [String])?
    private let accessibilityChecker: @MainActor () -> Bool
    private let startupTimeout: Duration
    private let shutdownGraceTimeout: Duration

    private var midiReceiverHandle: (any ProcessHandle)?
    private var controllerServerHandle: (any ProcessHandle)?

    private var midiReceiverReady = false
    private var controllerServerReady = false
    private var lastMidiReceiverStderrReason: String?
    private var lastControllerServerStderrReason: String?
    private var intentionalStop = false
    private var activeGeneration: UInt64 = 0

    init(
        configurationProvider: @escaping @Sendable () -> RuntimeConfiguration = { RuntimeLocator.bundled() },
        validator: @escaping @Sendable (RuntimeConfiguration) -> [RuntimeArtifactIssue] = { RuntimeLocator.validate($0) },
        launcher: any ProcessLaunching = SystemProcessLauncher(),
        orphanCleaner: (@Sendable (RuntimeConfiguration, Set<pid_t>) -> [String])? = nil,
        accessibilityChecker: @escaping @MainActor () -> Bool = { PermissionsInspector.isAccessibilityTrusted() },
        startupTimeout: Duration = .seconds(6),
        shutdownGraceTimeout: Duration = .seconds(2)
    ) {
        self.configurationProvider = configurationProvider
        self.validator = validator
        self.launcher = launcher
        self.orphanCleaner = orphanCleaner
        self.accessibilityChecker = accessibilityChecker
        self.startupTimeout = startupTimeout
        self.shutdownGraceTimeout = shutdownGraceTimeout
        self.accessibilityTrusted = accessibilityChecker()
    }

    var allEnginesRunning: Bool {
        if case .running = midiReceiverState, case .running = controllerServerState {
            return true
        }
        return false
    }

    var hasAnyActiveProcess: Bool {
        midiReceiverState.isActive || controllerServerState.isActive
    }

    var currentTrackedServerDescendantPIDs: [Int32] {
        controllerServerHandle?.trackedDescendantPIDs ?? []
    }

    func refreshAccessibilityStatus() {
        accessibilityTrusted = accessibilityChecker()
        if !accessibilityTrusted, case .ready = keyboardBridgeState {
            keyboardBridgeState = .permissionRequired("Grant Accessibility permission in System Settings")
        } else if accessibilityTrusted, case .permissionRequired = keyboardBridgeState {
            keyboardBridgeState = controllerServerReady ? .ready : .idle
        }
    }

    /// Starts the MIDI receiver and Node controller server in deterministic order.
    /// Safe against repeated calls: returns immediately if already starting or running.
    func startAll() async {
        guard !isTransitioning else {
            appendLog(source: "Lifecycle", stream: .lifecycle, line: "Start ignored: transition already in progress.")
            return
        }
        guard !allEnginesRunning else {
            appendLog(source: "Lifecycle", stream: .lifecycle, line: "Start ignored: engines are already running.")
            return
        }

        // If partially active (e.g. half-failed state), stop cleanly before launching fresh.
        if hasAnyActiveProcess {
            await stopAll()
        }

        isTransitioning = true
        intentionalStop = false
        lastError = nil
        activeGeneration &+= 1
        let runGeneration = activeGeneration

        defer {
            if activeGeneration == runGeneration {
                isTransitioning = false
            }
        }

        accessibilityTrusted = accessibilityChecker()
        let config = configurationProvider()
        let issues = validator(config)

        if !issues.isEmpty {
            let summary = issues.map { "\($0.component): \($0.reason)" }.joined(separator: "; ")
            applyMissingExecutableFailure(issues: issues, summary: summary)
            return
        }

        // Reclaim any orphaned runtime processes left over from a prior SIGKILL/crash/rebuild
        // so ports (such as 127.0.0.1:8080) and CoreMIDI endpoints are free before startup.
        let excludedPIDs: Set<pid_t> = Set(
            [midiReceiverHandle?.processIdentifier, controllerServerHandle?.processIdentifier]
                .compactMap { $0 }
        )
        let cleanupNotes: [String]
        if let orphanCleaner {
            cleanupNotes = orphanCleaner(config, excludedPIDs)
        } else if launcher is SystemProcessLauncher {
            cleanupNotes = ProcessTreeCleaner.cleanupOrphanedBundledRuntime(
                matching: config,
                excludingPIDs: excludedPIDs
            )
        } else {
            cleanupNotes = []
        }
        for note in cleanupNotes {
            appendLog(source: "Lifecycle", stream: .lifecycle, line: note)
            onDiagnosticEvent?(.warning, "Lifecycle", note)
        }

        // Step 1: Launch native Swift MIDI receiver
        midiReceiverState = .starting
        midiReceiverReady = false
        lastMidiReceiverStderrReason = nil
        lastControllerServerStderrReason = nil
        appendLog(source: "Lifecycle", stream: .lifecycle, line: "Starting Swift MIDI receiver...")

        do {
            let receiverHandle = try launchMidiReceiver(config: config, generation: runGeneration)
            midiReceiverHandle = receiverHandle

            let receiverBecameReady = await waitForReadiness(
                timeout: startupTimeout,
                generation: runGeneration,
                condition: { [weak self] in
                    guard let self else { return false }
                    if case .failed = self.midiReceiverState { return true }
                    return self.midiReceiverReady
                }
            )

            guard activeGeneration == runGeneration, !intentionalStop else {
                midiReceiverHandle = nil
                await stopHandle(receiverHandle, label: "Swift MIDI Receiver")
                return
            }

            if case .failed(let failure) = midiReceiverState {
                lastError = failure.message
                midiReceiverHandle = nil
                return
            }

            if !receiverBecameReady || !midiReceiverReady {
                let failure = ProcessFailure(
                    kind: .startupTimeout,
                    message: "Swift MIDI receiver timed out waiting for CoreMIDI readiness."
                )
                midiReceiverHandle = nil
                midiReceiverState = .failed(failure)
                lastError = failure.message
                appendLog(source: "MIDI Receiver", stream: .stderr, line: failure.message)
                onDiagnosticEvent?(.error, "MIDI Receiver", failure.message)
                await stopHandle(receiverHandle, label: "Swift MIDI Receiver")
                return
            }

            midiReceiverState = .running(pid: receiverHandle.processIdentifier)
            onDiagnosticEvent?(.info, "MIDI Receiver", "Swift MIDI receiver active (PID \(receiverHandle.processIdentifier)).")
        } catch {
            let failure = ProcessFailure(
                kind: .launchFailed,
                message: "Failed to launch Swift MIDI receiver: \(error.localizedDescription)"
            )
            midiReceiverState = .failed(failure)
            lastError = failure.message
            appendLog(source: "MIDI Receiver", stream: .stderr, line: failure.message)
            onDiagnosticEvent?(.error, "MIDI Receiver", failure.message)
            return
        }

        // Step 2: Launch Node.js/TypeScript controller server (owns mac-midi-output & keyboard-bridge)
        controllerServerState = .starting
        controllerServerReady = false
        midiOutputBridgeState = .starting
        keyboardBridgeState = .starting
        pairingCode = nil
        websocketListenEndpoint = nil
        appendLog(source: "Lifecycle", stream: .lifecycle, line: "Starting Node controller server...")

        do {
            let serverHandle = try launchControllerServer(config: config, generation: runGeneration)
            controllerServerHandle = serverHandle

            let serverBecameReady = await waitForReadiness(
                timeout: startupTimeout,
                generation: runGeneration,
                condition: { [weak self] in
                    guard let self else { return false }
                    if case .failed = self.controllerServerState { return true }
                    return self.controllerServerReady
                        && self.pairingCode != nil
                        && self.midiOutputBridgeState != .starting
                        && self.keyboardBridgeState != .starting
                }
            )

            guard activeGeneration == runGeneration, !intentionalStop else {
                controllerServerHandle = nil
                await stopHandle(serverHandle, label: "Controller Server")
                await stopMidiReceiverOnly()
                return
            }

            if case .failed(let failure) = controllerServerState {
                lastError = failure.message
                controllerServerHandle = nil
                await stopMidiReceiverOnly()
                return
            }

            if !serverBecameReady || !controllerServerReady {
                let failure = ProcessFailure(
                    kind: .startupTimeout,
                    message: "Controller server timed out waiting for WebSocket listener readiness."
                )
                controllerServerHandle = nil
                controllerServerState = .failed(failure)
                midiOutputBridgeState = .failed("Server startup timed out")
                keyboardBridgeState = .failed("Server startup timed out")
                lastError = failure.message
                appendLog(source: "Controller Server", stream: .stderr, line: failure.message)
                onDiagnosticEvent?(.error, "Server", failure.message)

                await stopHandle(serverHandle, label: "Controller Server")
                await stopMidiReceiverOnly()
                return
            }

            serverHandle.refreshTrackedDescendants()
            controllerServerState = .running(pid: serverHandle.processIdentifier)
            if !accessibilityTrusted {
                keyboardBridgeState = .permissionRequired("Grant Accessibility permission for keyboard events")
            }
            onDiagnosticEvent?(.info, "Server", "Controller server running (PID \(serverHandle.processIdentifier)).")
        } catch {
            let failure = ProcessFailure(
                kind: .launchFailed,
                message: "Failed to launch controller server: \(error.localizedDescription)"
            )
            controllerServerState = .failed(failure)
            midiOutputBridgeState = .failed(failure.message)
            keyboardBridgeState = .failed(failure.message)
            lastError = failure.message
            appendLog(source: "Controller Server", stream: .stderr, line: failure.message)
            onDiagnosticEvent?(.error, "Server", failure.message)
            await stopMidiReceiverOnly()
        }
    }

    /// Gracefully shuts down the controller server first (allowing child bridges to flush/exit),
    /// then stops the Swift MIDI receiver. Safe to call repeatedly.
    func stopAll() async {
        intentionalStop = true
        activeGeneration &+= 1
        isTransitioning = true

        defer {
            isTransitioning = false
        }

        if let serverHandle = controllerServerHandle {
            controllerServerHandle = nil
            controllerServerState = .stopping
            appendLog(source: "Lifecycle", stream: .lifecycle, line: "Stopping controller server gracefully...")
            await stopHandle(serverHandle, label: "Controller Server")
        }

        controllerServerState = .stopped
        controllerServerReady = false
        pairingCode = nil
        websocketListenEndpoint = nil
        midiOutputBridgeState = .stopped
        keyboardBridgeState = .stopped

        await stopMidiReceiverOnly()
        appendLog(source: "Lifecycle", stream: .lifecycle, line: "All internal processes stopped cleanly.")
        onDiagnosticEvent?(.info, "Lifecycle", "Internal processing engines stopped cleanly.")
    }

    func restartAll() async {
        appendLog(source: "Lifecycle", stream: .lifecycle, line: "Restarting internal processing engines...")
        await stopAll()
        await startAll()
    }

    /// Synchronous teardown for application quit (`applicationWillTerminate`) to guarantee zero orphan processes.
    func terminateAllSynchronously() {
        intentionalStop = true
        activeGeneration &+= 1

        let handles = [controllerServerHandle, midiReceiverHandle].compactMap { $0 }
        controllerServerHandle = nil
        midiReceiverHandle = nil

        for handle in handles {
            handle.terminate()
        }

        let deadline = Date().addingTimeInterval(0.8)
        while Date() < deadline && handles.contains(where: { $0.isRunning }) {
            Thread.sleep(forTimeInterval: 0.04)
        }

        for handle in handles {
            handle.forceKill()
        }

        controllerServerState = .stopped
        midiReceiverState = .stopped
        midiOutputBridgeState = .stopped
        keyboardBridgeState = .stopped
    }

    func clearLogs() {
        consoleLogs.removeAll()
    }

    // MARK: - Launch Helpers

    private func applyMissingExecutableFailure(issues: [RuntimeArtifactIssue], summary: String) {
        lastError = summary
        for issue in issues {
            appendLog(source: issue.component, stream: .stderr, line: issue.reason)
        }

        let missingReceiver = issues.contains { $0.component == "Swift MIDI Receiver" }
        let missingServer = issues.contains {
            $0.component == "Node.js Runtime" || $0.component == "Controller Server Entry"
        }
        let missingMidiOutput = issues.contains { $0.component == "MIDI Output Bridge" }
        let missingKeyboard = issues.contains { $0.component == "Keyboard Bridge" }

        if missingReceiver {
            midiReceiverState = .failed(ProcessFailure(
                kind: .missingExecutable,
                message: "Missing Swift MIDI receiver executable"
            ))
        }
        if missingServer || missingMidiOutput || missingKeyboard {
            controllerServerState = .failed(ProcessFailure(
                kind: .missingExecutable,
                message: summary
            ))
        }
        if missingMidiOutput {
            midiOutputBridgeState = .failed("Missing mac-midi-output binary")
        }
        if missingKeyboard {
            keyboardBridgeState = .failed("Missing keyboard-bridge binary")
        }

        onDiagnosticEvent?(.error, "Runtime", summary)
    }

    private func launchMidiReceiver(
        config: RuntimeConfiguration,
        generation: UInt64
    ) throws -> any ProcessHandle {
        let request = ProcessLaunchRequest(
            executableURL: config.midiReceiverExecutableURL,
            arguments: ["--summary-only", "--no-echo"],
            workingDirectoryURL: config.midiReceiverExecutableURL.deletingLastPathComponent(),
            environment: config.environmentOverrides
        )

        return try launcher.launch(
            request,
            onLine: { [weak self] stream, line in
                Task { @MainActor [weak self] in
                    self?.handleMidiReceiverOutput(stream: stream, line: line, generation: generation)
                }
            },
            onExit: { [weak self] exitStatus in
                Task { @MainActor [weak self] in
                    self?.handleMidiReceiverExit(exitStatus, generation: generation)
                }
            }
        )
    }

    private func launchControllerServer(
        config: RuntimeConfiguration,
        generation: UInt64
    ) throws -> any ProcessHandle {
        let request = ProcessLaunchRequest(
            executableURL: config.nodeExecutableURL,
            arguments: [config.serverEntryURL.path],
            workingDirectoryURL: config.serverWorkingDirectoryURL,
            environment: config.environmentOverrides
        )

        return try launcher.launch(
            request,
            onLine: { [weak self] stream, line in
                Task { @MainActor [weak self] in
                    self?.handleControllerServerOutput(stream: stream, line: line, generation: generation)
                }
            },
            onExit: { [weak self] exitStatus in
                Task { @MainActor [weak self] in
                    self?.handleControllerServerExit(exitStatus, generation: generation)
                }
            }
        )
    }

    // MARK: - Output Parsing & Readiness

    private func handleMidiReceiverOutput(
        stream: ProcessOutputStream,
        line: String,
        generation: UInt64
    ) {
        guard generation == activeGeneration else { return }
        appendLog(source: "MIDI Receiver", stream: stream, line: line)
        if stream == .stderr {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lastMidiReceiverStderrReason = trimmed
            }
        }

        if line.contains("Created virtual MIDI destination:") || line.contains("Listening for CoreMIDI events") {
            midiReceiverReady = true
        } else if line.contains("Connected to MIDI source") {
            midiTelemetrySummary = "Listening · \(line.components(separatedBy: ": ").last ?? "Connected")"
        } else if line.contains("[RATE]") {
            midiTelemetrySummary = line.replacingOccurrences(of: #"^\[.*?\]\s*"#, with: "", options: .regularExpression)
        }
    }

    private func handleControllerServerOutput(
        stream: ProcessOutputStream,
        line: String,
        generation: UInt64
    ) {
        guard generation == activeGeneration else { return }
        appendLog(source: "Controller Server", stream: stream, line: line)
        if stream == .stderr {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && (trimmed.localizedCaseInsensitiveContains("Error:") || lastControllerServerStderrReason == nil) {
                lastControllerServerStderrReason = trimmed
            }
        }

        if let range = line.range(of: "Server listening on ") {
            websocketListenEndpoint = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            controllerServerReady = true
            controllerServerHandle?.refreshTrackedDescendants()
        } else if let range = line.range(of: "Pairing code: ") {
            let code = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            pairingCode = code
            onDiagnosticEvent?(.info, "Server", "Pairing code issued: \(code)")
        } else if line.contains("MIDI bridge ready:") {
            midiOutputBridgeState = .ready
            controllerServerHandle?.refreshTrackedDescendants()
            onDiagnosticEvent?(.info, "MIDI", line)
        } else if line.contains("MIDI bridge binary not found") || line.contains("MIDI bridge error:") || line.contains("MIDI bridge exited") {
            midiOutputBridgeState = .failed(line)
            onDiagnosticEvent?(.warning, "MIDI", line)
        } else if line.contains("Keyboard bridge ready.") {
            keyboardBridgeState = accessibilityTrusted
                ? .ready
                : .permissionRequired("Grant Accessibility permission for keyboard events")
            controllerServerHandle?.refreshTrackedDescendants()
            onDiagnosticEvent?(.info, "Keyboard", line)
        } else if line.contains("Keyboard bridge error:") || line.contains("Keyboard bridge exited") {
            keyboardBridgeState = .failed(line)
            onDiagnosticEvent?(.warning, "Keyboard", line)
        }
    }

    // MARK: - Termination Handling

    private func handleMidiReceiverExit(_ exitStatus: ProcessExitStatus, generation: UInt64) {
        guard generation == activeGeneration else { return }
        guard midiReceiverHandle != nil else { return }
        midiReceiverHandle = nil
        midiReceiverReady = false

        if intentionalStop || midiReceiverState == .stopping || midiReceiverState == .stopped {
            midiReceiverState = .stopped
            return
        }

        let baseMessage = "Swift MIDI receiver exited unexpectedly (code \(exitStatus.status))."
        let failure = ProcessFailure(
            kind: .exitedUnexpectedly(exitStatus.status),
            message: baseMessage
        )
        midiReceiverState = .failed(failure)
        lastError = lastMidiReceiverStderrReason.map { "\(baseMessage) \($0)" } ?? baseMessage
        appendLog(source: "MIDI Receiver", stream: .stderr, line: lastError ?? failure.message)
        onDiagnosticEvent?(.error, "MIDI Receiver", lastError ?? failure.message)
    }

    private func handleControllerServerExit(_ exitStatus: ProcessExitStatus, generation: UInt64) {
        guard generation == activeGeneration else { return }
        guard let handle = controllerServerHandle else { return }
        controllerServerHandle = nil
        controllerServerReady = false
        pairingCode = nil
        websocketListenEndpoint = nil

        if intentionalStop || controllerServerState == .stopping || controllerServerState == .stopped {
            controllerServerState = .stopped
            midiOutputBridgeState = .stopped
            keyboardBridgeState = .stopped
            return
        }

        // Ensure no orphaned keyboard-bridge or mac-midi-output processes survive a server crash.
        handle.forceKill()

        let baseMessage = "Controller server exited unexpectedly (code \(exitStatus.status))."
        let failure = ProcessFailure(
            kind: .exitedUnexpectedly(exitStatus.status),
            message: baseMessage
        )
        controllerServerState = .failed(failure)
        midiOutputBridgeState = .failed("Controller server exited")
        keyboardBridgeState = .failed("Controller server exited")
        lastError = lastControllerServerStderrReason.map { "\(baseMessage) \($0)" } ?? baseMessage
        appendLog(source: "Controller Server", stream: .stderr, line: lastError ?? failure.message)
        onDiagnosticEvent?(.error, "Server", lastError ?? failure.message)
    }

    // MARK: - Shutdown & Readiness Utilities

    private func stopMidiReceiverOnly() async {
        if let receiverHandle = midiReceiverHandle {
            midiReceiverHandle = nil
            midiReceiverState = .stopping
            appendLog(source: "Lifecycle", stream: .lifecycle, line: "Stopping Swift MIDI receiver gracefully...")
            await stopHandle(receiverHandle, label: "Swift MIDI Receiver")
        }
        midiReceiverState = .stopped
        midiReceiverReady = false
        midiTelemetrySummary = nil
    }

    private func stopHandle(_ handle: any ProcessHandle, label: String) async {
        if handle.isRunning {
            handle.terminate()

            let exitedGracefully = await waitUntil(timeout: shutdownGraceTimeout) {
                !handle.isRunning
            }

            if !exitedGracefully {
                appendLog(
                    source: label,
                    stream: .lifecycle,
                    line: "\(label) did not exit within grace window; forcing termination."
                )
                handle.forceKill()
                await Task.yield()
            }
        }
        // Clean up any tracked child processes just in case.
        handle.forceKill()
    }

    private func waitForReadiness(
        timeout: Duration,
        generation: UInt64,
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        await waitUntil(timeout: timeout) { [weak self] in
            guard let self, self.activeGeneration == generation, !self.intentionalStop else {
                return true
            }
            return condition()
        }
    }

    private func waitUntil(
        timeout: Duration,
        pollInterval: Duration = .milliseconds(25),
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)

        while !condition() {
            if clock.now >= deadline {
                return false
            }
            try? await clock.sleep(for: pollInterval)
        }
        return true
    }

    private func appendLog(source: String, stream: ProcessOutputStream, line: String) {
        let entry = ProcessLogEntry(source: source, stream: stream, line: line)
        consoleLogs.insert(entry, at: 0)
        if consoleLogs.count > Self.maxConsoleLines {
            consoleLogs.removeLast(consoleLogs.count - Self.maxConsoleLines)
        }
    }
}
