import Foundation

/// Explicit file system locations for the bundled companion runtime.
/// Never relies on the user's interactive shell or Homebrew PATH.
nonisolated struct RuntimeConfiguration: Equatable, Sendable {
    let nodeExecutableURL: URL
    let serverEntryURL: URL
    let serverWorkingDirectoryURL: URL
    let midiReceiverExecutableURL: URL
    let midiOutputExecutableURL: URL
    let keyboardBridgeExecutableURL: URL
    let environmentOverrides: [String: String]

    init(
        nodeExecutableURL: URL,
        serverEntryURL: URL,
        serverWorkingDirectoryURL: URL,
        midiReceiverExecutableURL: URL,
        midiOutputExecutableURL: URL,
        keyboardBridgeExecutableURL: URL,
        environmentOverrides: [String: String] = [:]
    ) {
        self.nodeExecutableURL = nodeExecutableURL
        self.serverEntryURL = serverEntryURL
        self.serverWorkingDirectoryURL = serverWorkingDirectoryURL
        self.midiReceiverExecutableURL = midiReceiverExecutableURL
        self.midiOutputExecutableURL = midiOutputExecutableURL
        self.keyboardBridgeExecutableURL = keyboardBridgeExecutableURL
        self.environmentOverrides = environmentOverrides
    }
}

nonisolated struct RuntimeArtifactIssue: Equatable, Sendable {
    let component: String
    let path: String
    let reason: String
}

nonisolated enum RuntimeLocator {
    /// Resolves all executables and server entry scripts strictly from the app bundle's `Contents/Resources/Runtime`.
    static func bundled(in bundle: Bundle = .main) -> RuntimeConfiguration {
        let runtimeRoot = (bundle.resourceURL ?? bundle.bundleURL.appendingPathComponent("Contents/Resources"))
            .appendingPathComponent("Runtime", isDirectory: true)

        let nodeExecutable = runtimeRoot
            .appendingPathComponent("bin/node", isDirectory: false)
        let serverDir = runtimeRoot
            .appendingPathComponent("server", isDirectory: true)
        let serverEntry = serverDir
            .appendingPathComponent("src/index.mjs", isDirectory: false)
        let keyboardBridge = serverDir
            .appendingPathComponent("native/keyboard-bridge", isDirectory: false)
        let midiReleaseDir = runtimeRoot
            .appendingPathComponent("poc/mac-midi-receiver/.build/release", isDirectory: true)
        let midiReceiver = midiReleaseDir
            .appendingPathComponent("mac-midi-receiver", isDirectory: false)
        let midiOutput = midiReleaseDir
            .appendingPathComponent("mac-midi-output", isDirectory: false)

        return RuntimeConfiguration(
            nodeExecutableURL: nodeExecutable,
            serverEntryURL: serverEntry,
            serverWorkingDirectoryURL: serverDir,
            midiReceiverExecutableURL: midiReceiver,
            midiOutputExecutableURL: midiOutput,
            keyboardBridgeExecutableURL: keyboardBridge
        )
    }

    /// Validates that required executables exist and have executable permissions.
    static func validate(
        _ configuration: RuntimeConfiguration,
        fileManager: FileManager = .default
    ) -> [RuntimeArtifactIssue] {
        var issues: [RuntimeArtifactIssue] = []

        let requiredExecutables: [(String, URL)] = [
            ("Swift MIDI Receiver", configuration.midiReceiverExecutableURL),
            ("Node.js Runtime", configuration.nodeExecutableURL),
            ("MIDI Output Bridge", configuration.midiOutputExecutableURL),
            ("Keyboard Bridge", configuration.keyboardBridgeExecutableURL)
        ]

        for (name, url) in requiredExecutables {
            let path = url.path
            if !fileManager.fileExists(atPath: path) {
                issues.append(RuntimeArtifactIssue(
                    component: name,
                    path: path,
                    reason: "Executable not found at \(path)"
                ))
            } else if !fileManager.isExecutableFile(atPath: path) {
                issues.append(RuntimeArtifactIssue(
                    component: name,
                    path: path,
                    reason: "File exists but is not executable at \(path)"
                ))
            }
        }

        let serverPath = configuration.serverEntryURL.path
        if !fileManager.fileExists(atPath: serverPath) {
            issues.append(RuntimeArtifactIssue(
                component: "Controller Server Entry",
                path: serverPath,
                reason: "Server entrypoint not found at \(serverPath)"
            ))
        }

        return issues
    }
}
