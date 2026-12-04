import SwiftUI
import UIKit

@main
struct MidiSenderPoCApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = MidiSenderViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .onChange(of: scenePhase) { _, newPhase in
                    model.handleScenePhaseChange(newPhase)
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: UIApplication.willTerminateNotification
                )) { _ in
                    model.shutdown()
                }
        }
    }
}
