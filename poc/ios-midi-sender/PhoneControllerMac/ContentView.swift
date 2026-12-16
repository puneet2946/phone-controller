import SwiftUI

struct ContentView: View {
    @Bindable var model: CompanionViewModel

    var body: some View {
        MainWindowView(model: model)
    }
}

#Preview("Disconnected · Light") {
    let model = CompanionViewModel(initialPreset: .disconnected)
    model.lifecycleManager.pairingCode = "744863"
    return ContentView(model: model)
        .frame(width: 960, height: 630)
        .preferredColorScheme(.light)
}

#Preview("Connecting · Light") {
    let model = CompanionViewModel(initialPreset: .connecting)
    model.lifecycleManager.pairingCode = "744863"
    return ContentView(model: model)
        .frame(width: 960, height: 630)
        .preferredColorScheme(.light)
}

#Preview("Connected · Dark") {
    ContentView(model: CompanionViewModel(initialPreset: .connected))
        .frame(width: 960, height: 630)
        .preferredColorScheme(.dark)
}

#Preview("Error · Dark") {
    ContentView(model: CompanionViewModel(initialPreset: .error))
        .frame(width: 960, height: 630)
        .preferredColorScheme(.dark)
}
