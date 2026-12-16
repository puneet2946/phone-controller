import AppKit
import Darwin
import SwiftUI

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var lifecycleManager: ProcessLifecycleManager?
    weak var usbTransport: USBTransportCoordinator?
    var showMainWindowOnLaunch = false
    var onDidFinishLaunching: (@MainActor () -> Void)?

    private var sigtermSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let appIcon = NSImage(contentsOf: icnsURL)
        {
            NSApplication.shared.applicationIconImage = appIcon
        }

        if showMainWindowOnLaunch {
            NSApplication.shared.setActivationPolicy(.regular)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }

        Darwin.signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            NSApplication.shared.terminate(nil)
        }
        source.resume()
        sigtermSource = source

        let launchHandler = onDidFinishLaunching
        onDidFinishLaunching = nil
        launchHandler?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        sigtermSource?.cancel()
        sigtermSource = nil
        usbTransport?.stopSynchronously()
        lifecycleManager?.terminateAllSynchronously()
    }
}

@main
struct PhoneControllerMacApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @State private var model: CompanionViewModel
    private let openMainWindowOnLaunch: Bool

    init() {
        let args = ProcessInfo.processInfo.arguments
        let env = ProcessInfo.processInfo.environment
        let initialPreset = Self.resolveInitialPreset(from: args)
        let isPreviewEnv = env["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        let isUnitTestHost = env["XCTestConfigurationFilePath"] != nil || env["XCTestSessionIdentifier"] != nil
        let autoManage = !isPreviewEnv && !isUnitTestHost && !args.contains("--no-auto-start")
        let showMainOnLaunch = args.contains("--show-main-window") || args.contains { $0.hasPrefix("--preview-state=") }

        let lifecycle = ProcessLifecycleManager()
        let usbTransport = USBTransportCoordinator()
        let viewModel = CompanionViewModel(
            initialPreset: initialPreset,
            lifecycleManager: lifecycle,
            usbTransport: usbTransport,
            manageProcesses: autoManage
        )
        _model = State(initialValue: viewModel)
        self.openMainWindowOnLaunch = showMainOnLaunch

        if !isPreviewEnv && !isUnitTestHost {
            appDelegate.showMainWindowOnLaunch = showMainOnLaunch
            appDelegate.lifecycleManager = viewModel.lifecycleManager
            appDelegate.usbTransport = viewModel.usbTransport
            appDelegate.onDidFinishLaunching = { [weak viewModel] in
                guard let viewModel else { return }
                Task { @MainActor in
                    await viewModel.startEnginesIfConfigured()
                }
            }
        }
    }

    var body: some Scene {
        MenuBarExtra("PhoneController", systemImage: model.menuBarSystemImage) {
            MenuBarPopoverView(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("PhoneController", id: "main") {
            ContentView(model: model)
                .task {
                    appDelegate.lifecycleManager = model.lifecycleManager
                    appDelegate.usbTransport = model.usbTransport
                    await model.startEnginesIfConfigured()
                }
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 960, height: 630)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(openMainWindowOnLaunch ? .presented : .suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandMenu("Companion") {
                Button("Diagnostics & Inspector") {
                    model.isDiagnosticsPresented = true
                }
                .keyboardShortcut("d", modifiers: .command)

                Button("Reconnect USB-C Tunnel") {
                    model.reconnectUSB()
                }
                .disabled(!model.manageProcesses)

                Divider()

                Button(model.lifecycleManager.hasAnyActiveProcess ? "Stop Processing Engines" : "Start Processing Engines") {
                    Task { await model.toggleEngines() }
                }
                .disabled(!model.manageProcesses || model.lifecycleManager.isTransitioning)

                Button("Restart Processing Engines") {
                    Task { await model.restartEngines() }
                }
                .disabled(!model.manageProcesses || model.lifecycleManager.isTransitioning)

                Divider()

                Menu("Preview Connection State") {
                    ForEach(PreviewConnectionPreset.allCases) { preset in
                        Button(preset.rawValue) {
                            model.applyPreviewPreset(preset)
                        }
                    }
                }
            }
        }

        Window("Diagnostics & Transport Inspector", id: "diagnostics") {
            DiagnosticsView(model: model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView(model: model)
        }
        .defaultLaunchBehavior(.suppressed)
    }

    private static func resolveInitialPreset(from arguments: [String]) -> PreviewConnectionPreset {
        guard let flag = arguments.first(where: { $0.hasPrefix("--preview-state=") }) else {
            return .disconnected
        }
        let value = String(flag.dropFirst("--preview-state=".count)).lowercased()
        switch value {
        case "connecting":
            return .connecting
        case "connected":
            return .connected
        case "error":
            return .error
        default:
            return .disconnected
        }
    }
}
