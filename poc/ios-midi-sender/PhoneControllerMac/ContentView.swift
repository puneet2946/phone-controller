import SwiftUI

struct ContentView: View {
    @Bindable var model: CompanionViewModel

    var body: some View {
        MainWindowView(model: model)
    }
}

#Preview("Disconnected") {
    ContentView(model: CompanionViewModel(initialPreset: .disconnected))
        .frame(width: 860, height: 560)
}

#Preview("Connecting") {
    ContentView(model: CompanionViewModel(initialPreset: .connecting))
        .frame(width: 860, height: 560)
}

#Preview("Connected") {
    ContentView(model: CompanionViewModel(initialPreset: .connected))
        .frame(width: 860, height: 560)
}

#Preview("Error") {
    ContentView(model: CompanionViewModel(initialPreset: .error))
        .frame(width: 860, height: 560)
}
