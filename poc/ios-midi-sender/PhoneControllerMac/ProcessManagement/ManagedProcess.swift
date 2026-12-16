import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

nonisolated enum ManagedProcessID: String, CaseIterable, Identifiable, Sendable {
    case midiReceiver
    case controllerServer

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .midiReceiver:
            return "Swift MIDI Receiver"
        case .controllerServer:
            return "Controller Server"
        }
    }
}

nonisolated enum ProcessFailureKind: Equatable, Sendable {
    case missingExecutable
    case startupTimeout
    case launchFailed
    case exitedUnexpectedly(Int32)
}

nonisolated struct ProcessFailure: Equatable, Error, Sendable {
    let kind: ProcessFailureKind
    let message: String
}

nonisolated enum ProcessRunState: Equatable, Sendable {
    case stopped
    case starting
    case running(pid: Int32)
    case stopping
    case failed(ProcessFailure)

    var isActive: Bool {
        switch self {
        case .starting, .running, .stopping:
            return true
        case .stopped, .failed:
            return false
        }
    }

    var label: String {
        switch self {
        case .stopped:
            return "Stopped"
        case .starting:
            return "Starting"
        case .running(let pid):
            return "Running (PID \(pid))"
        case .stopping:
            return "Stopping"
        case .failed(let failure):
            return "Error (\(failure.message))"
        }
    }
}

/// Lifecycle state for subprocesses owned directly by the Node controller server.
nonisolated enum DependencyBridgeState: Equatable, Sendable {
    case idle
    case starting
    case ready
    case permissionRequired(String)
    case failed(String)
    case stopped

    var shortLabel: String {
        switch self {
        case .idle:
            return "STANDBY"
        case .starting:
            return "STARTING"
        case .ready:
            return "READY"
        case .permissionRequired:
            return "SETUP"
        case .failed:
            return "ERROR"
        case .stopped:
            return "STOPPED"
        }
    }
}

nonisolated enum ProcessOutputStream: String, Sendable {
    case stdout = "OUT"
    case stderr = "ERR"
    case lifecycle = "SYS"
}

nonisolated struct ProcessLogEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let source: String
    let stream: ProcessOutputStream
    let line: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        source: String,
        stream: ProcessOutputStream,
        line: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.stream = stream
        self.line = line
    }
}

nonisolated struct ProcessLaunchRequest: Sendable {
    let executableURL: URL
    let arguments: [String]
    let workingDirectoryURL: URL?
    let environment: [String: String]
}

nonisolated struct ProcessExitStatus: Equatable, Sendable {
    let status: Int32
    let reason: Process.TerminationReason
}

nonisolated protocol ProcessHandle: AnyObject, Sendable {
    var processIdentifier: Int32 { get }
    var isRunning: Bool { get }
    var trackedDescendantPIDs: [Int32] { get }
    func refreshTrackedDescendants()
    func terminate()
    func forceKill()
    func waitUntilExit()
}

nonisolated extension ProcessHandle {
    var trackedDescendantPIDs: [Int32] { [] }
    func refreshTrackedDescendants() {}
}

nonisolated protocol ProcessLaunching: Sendable {
    func launch(
        _ request: ProcessLaunchRequest,
        onLine: @escaping @Sendable (ProcessOutputStream, String) -> Void,
        onExit: @escaping @Sendable (ProcessExitStatus) -> Void
    ) throws -> any ProcessHandle
}

// MARK: - BSD Child Process Discovery (Orphan Prevention)

@_silgen_name("proc_listallpids")
private nonisolated func darwinProcListAllPids(
    _ buffer: UnsafeMutableRawPointer?,
    _ buffersize: Int32
) -> Int32

@_silgen_name("proc_listchildpids")
private nonisolated func darwinProcListChildPids(
    _ ppid: pid_t,
    _ buffer: UnsafeMutableRawPointer?,
    _ buffersize: Int32
) -> Int32

@_silgen_name("proc_pidpath")
private nonisolated func darwinProcPidPath(
    _ pid: pid_t,
    _ buffer: UnsafeMutableRawPointer?,
    _ buffersize: UInt32
) -> Int32

nonisolated enum ProcessTreeCleaner {
    static func allRunningPIDs() -> [pid_t] {
        let estimatedCount = darwinProcListAllPids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        let capacity = max(Int(estimatedCount) + 128, 1024)
        var pids = [pid_t](repeating: 0, count: capacity)
        let bufferByteSize = Int32(capacity * MemoryLayout<pid_t>.size)
        let returnedCount = pids.withUnsafeMutableBytes { rawBuffer in
            darwinProcListAllPids(rawBuffer.baseAddress, bufferByteSize)
        }
        guard returnedCount > 0 else { return [] }

        let actualCount = min(Int(returnedCount), pids.count)
        return pids.prefix(actualCount).filter { $0 > 0 }
    }

    /// Returns direct child PIDs for `parentPID` using Darwin `libproc` (no shell subprocesses).
    /// Note: `proc_listchildpids` returns the number of PID entries written (not byte count).
    static func directChildPIDs(of parentPID: pid_t) -> [pid_t] {
        guard parentPID > 0 else { return [] }
        let estimatedCount = darwinProcListChildPids(parentPID, nil, 0)
        guard estimatedCount > 0 else { return [] }

        let capacity = max(Int(estimatedCount), 64)
        var pids = [pid_t](repeating: 0, count: capacity)
        let bufferByteSize = Int32(capacity * MemoryLayout<pid_t>.size)
        let returnedCount = pids.withUnsafeMutableBytes { rawBuffer in
            darwinProcListChildPids(parentPID, rawBuffer.baseAddress, bufferByteSize)
        }
        guard returnedCount > 0 else { return [] }

        let actualCount = min(Int(returnedCount), pids.count)
        return pids.prefix(actualCount).filter { $0 > 0 }
    }

    static func executablePath(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = buffer.withUnsafeMutableBytes { rawBuffer in
            darwinProcPidPath(pid, rawBuffer.baseAddress, UInt32(rawBuffer.count))
        }
        guard length > 0 else { return nil }
        let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func sendSignalToDescendants(of parentPID: pid_t, signal: Int32) {
        let children = directChildPIDs(of: parentPID)
        for child in children {
            sendSignalToDescendants(of: child, signal: signal)
            _ = Darwin.kill(child, signal)
        }
    }

    /// Terminates orphaned processes belonging strictly to PhoneControllerMac's bundled `Runtime`
    /// left behind by a previous crash, SIGKILL, or Xcode rebuild (prevents `EADDRINUSE` on startup).
    @discardableResult
    static func cleanupOrphanedBundledRuntime(
        matching configuration: RuntimeConfiguration,
        excludingPIDs: Set<pid_t> = []
    ) -> [String] {
        let currentPID = getpid()
        let exactPaths: Set<String> = [
            configuration.nodeExecutableURL.standardizedFileURL.path,
            configuration.midiReceiverExecutableURL.standardizedFileURL.path,
            configuration.midiOutputExecutableURL.standardizedFileURL.path,
            configuration.keyboardBridgeExecutableURL.standardizedFileURL.path
        ]
        let bundledSuffixes = [
            "/PhoneControllerMac.app/Contents/Resources/Runtime/bin/node",
            "/PhoneControllerMac.app/Contents/Resources/Runtime/poc/mac-midi-receiver/.build/release/mac-midi-receiver",
            "/PhoneControllerMac.app/Contents/Resources/Runtime/poc/mac-midi-receiver/.build/release/mac-midi-output",
            "/PhoneControllerMac.app/Contents/Resources/Runtime/server/native/keyboard-bridge"
        ]

        var matchedTargets: [(pid: pid_t, path: String)] = []
        for pid in allRunningPIDs() {
            guard pid != currentPID, !excludingPIDs.contains(pid) else { continue }
            guard let path = executablePath(of: pid) else { continue }
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            let isMatch = exactPaths.contains(standardized)
                || bundledSuffixes.contains(where: { standardized.hasSuffix($0) })
            if isMatch {
                matchedTargets.append((pid, standardized))
            }
        }

        guard !matchedTargets.isEmpty else { return [] }

        var notes: [String] = []
        for target in matchedTargets {
            sendSignalToDescendants(of: target.pid, signal: SIGTERM)
            _ = Darwin.kill(target.pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline {
            let anyAlive = matchedTargets.contains { target in
                Darwin.kill(target.pid, 0) == 0
            }
            if !anyAlive {
                break
            }
            Thread.sleep(forTimeInterval: 0.04)
        }

        for target in matchedTargets {
            let name = URL(fileURLWithPath: target.path).lastPathComponent
            if Darwin.kill(target.pid, 0) == 0,
               let currentPath = executablePath(of: target.pid),
               URL(fileURLWithPath: currentPath).standardizedFileURL.path == target.path
            {
                sendSignalToDescendants(of: target.pid, signal: SIGKILL)
                _ = Darwin.kill(target.pid, SIGKILL)
                notes.append("Force-cleaned orphaned \(name) (PID \(target.pid))")
            } else {
                notes.append("Cleaned orphaned \(name) (PID \(target.pid))")
            }
        }

        return notes
    }
}

// MARK: - Thread-safe UTF-8 Line Buffer

private nonisolated final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)

        var lines: [String] = []
        let newlineByte = UInt8(ascii: "\n")

        while let newlineIndex = buffer.firstIndex(of: newlineByte) {
            let lineData = buffer[..<newlineIndex]
            buffer.removeSubrange(...newlineIndex)

            if var line = String(data: lineData, encoding: .utf8) {
                if line.hasSuffix("\r") {
                    line.removeLast()
                }
                lines.append(line)
            }
        }
        return lines
    }

    func flushRemaining() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !buffer.isEmpty else { return nil }
        defer { buffer.removeAll() }
        guard var line = String(data: buffer, encoding: .utf8) else { return nil }
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        return line.isEmpty ? nil : line
    }
}

// MARK: - Production Foundation.Process Wrapper

nonisolated final class FoundationProcessHandle: ProcessHandle, @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var trackedDescendants: [pid_t: String] = [:]

    init(process: Process) {
        self.process = process
    }

    var processIdentifier: Int32 {
        process.processIdentifier
    }

    var isRunning: Bool {
        process.isRunning
    }

    var trackedDescendantPIDs: [Int32] {
        lock.lock()
        defer { lock.unlock() }
        return Array(trackedDescendants.keys)
    }

    func refreshTrackedDescendants() {
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        let children = ProcessTreeCleaner.directChildPIDs(of: pid)
        guard !children.isEmpty else { return }

        var discovered: [(pid_t, String)] = []
        for childPID in children {
            if let path = ProcessTreeCleaner.executablePath(of: childPID) {
                discovered.append((childPID, path))
            }
        }

        lock.lock()
        for (childPID, path) in discovered {
            trackedDescendants[childPID] = path
        }
        lock.unlock()
    }

    func terminate() {
        refreshTrackedDescendants()
        if process.isRunning {
            process.terminate()
        }
    }

    func forceKill() {
        refreshTrackedDescendants()
        let pid = process.processIdentifier
        if pid > 0 {
            ProcessTreeCleaner.sendSignalToDescendants(of: pid, signal: SIGKILL)
            if process.isRunning {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }

        lock.lock()
        let leftover = trackedDescendants
        trackedDescendants.removeAll()
        lock.unlock()

        for (childPID, expectedPath) in leftover where childPID > 0 {
            // Verify path before signaling in case a child already exited and the PID was reused.
            if let currentPath = ProcessTreeCleaner.executablePath(of: childPID),
               currentPath == expectedPath {
                _ = Darwin.kill(childPID, SIGKILL)
            }
        }
    }

    func waitUntilExit() {
        process.waitUntilExit()
    }
}

nonisolated struct SystemProcessLauncher: ProcessLaunching {
    func launch(
        _ request: ProcessLaunchRequest,
        onLine: @escaping @Sendable (ProcessOutputStream, String) -> Void,
        onExit: @escaping @Sendable (ProcessExitStatus) -> Void
    ) throws -> any ProcessHandle {
        let process = Process()
        process.executableURL = request.executableURL
        process.arguments = request.arguments
        if let workingDirectoryURL = request.workingDirectoryURL {
            process.currentDirectoryURL = workingDirectoryURL
        }

        // Deterministic minimal environment — never relies on user shell or Homebrew PATH.
        var env: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSTemporaryDirectory(),
            "NODE_ENV": "production"
        ]
        for (key, value) in request.environment {
            env[key] = value
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutBuffer = LineBuffer()
        let stderrBuffer = LineBuffer()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                if let remainder = stdoutBuffer.flushRemaining() {
                    onLine(.stdout, remainder)
                }
                return
            }
            for line in stdoutBuffer.append(data) {
                onLine(.stdout, line)
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                if let remainder = stderrBuffer.flushRemaining() {
                    onLine(.stderr, remainder)
                }
                return
            }
            for line in stderrBuffer.append(data) {
                onLine(.stderr, line)
            }
        }

        let handle = FoundationProcessHandle(process: process)

        process.terminationHandler = { finishedProcess in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil

            if let tailOut = stdoutBuffer.flushRemaining() {
                onLine(.stdout, tailOut)
            }
            if let tailErr = stderrBuffer.flushRemaining() {
                onLine(.stderr, tailErr)
            }

            onExit(ProcessExitStatus(
                status: finishedProcess.terminationStatus,
                reason: finishedProcess.terminationReason
            ))
        }

        try process.run()
        return handle
    }
}

// MARK: - Accessibility Authorization Helper (Distinct from Input Monitoring)

enum PermissionsInspector {
    /// Checks Accessibility authorization required by `CGEventPost` (`keyboard-bridge`).
    /// Note: Distinct from Input Monitoring (`CGPreflightListenEventAccess`), which is NOT needed.
    @MainActor
    static func isAccessibilityTrusted(promptIfNeeded: Bool = false) -> Bool {
        if promptIfNeeded {
            // Request Accessibility prompt using standard key string without unsafe global concurrency warning
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted() || CGPreflightPostEventAccess()
    }

    @MainActor
    static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
