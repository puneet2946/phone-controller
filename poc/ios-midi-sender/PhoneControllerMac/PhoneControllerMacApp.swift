import SwiftUI

@main
struct PhoneControllerMacApp: App {
    @State private var model: CompanionViewModel

    init() {
        let initialPreset = Self.resolveInitialPreset(from: ProcessInfo.processInfo.arguments)
        _model = State(initialValue: CompanionViewModel(initialPreset: initialPreset))
    }

    var body: some Scene {
        Window("PhoneController", id: "main") {
            ContentView(model: model)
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
