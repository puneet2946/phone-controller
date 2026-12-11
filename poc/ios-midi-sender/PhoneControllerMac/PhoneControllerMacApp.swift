import AppKit
import SwiftUI

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var lifecycleManager: ProcessLifecycleManager?
    weak var usbTransport: USBTransportCoordinator?

    func applicationWillTerminate(_ notification: Notification) {
        usbTransport?.stopSynchronously()
        lifecycleManager?.terminateAllSynchronously()
    }
}

@main
struct PhoneControllerMacApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @State private var model: CompanionViewModel

    init() {
        let args = ProcessInfo.processInfo.arguments
        let env = ProcessInfo.processInfo.environment
        let initialPreset = Self.resolveInitialPreset(from: args)
        let isPreviewEnv = env["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        let isUnitTestHost = env["XCTestConfigurationFilePath"] != nil || env["XCTestSessionIdentifier"] != nil
        let autoManage = !isPreviewEnv && !isUnitTestHost && !args.contains("--no-auto-start")

        let lifecycle = ProcessLifecycleManager()
        let usbTransport = USBTransportCoordinator()
        let viewModel = CompanionViewModel(
            initialPreset: initialPreset,
            lifecycleManager: lifecycle,
            usbTransport: usbTransport,
            manageProcesses: autoManage
        )
        _model = State(initialValue: viewModel)
    }

    var body: some Scene {
        Window("PhoneController", id: "main") {
            ContentView(model: model)
                .task {
                    appDelegate.lifecycleManager = model.lifecycleManager
                    appDelegate.usbTransport = model.usbTransport
                    await model.startEnginesIfConfigured()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 860, height: 560)
        .windowResizability(.contentMinSize)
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

        Settings {
            SettingsView(model: model)
        }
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
