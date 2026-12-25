import HelperKit
import SwiftUI

@main
struct LeonidaHelperApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra("Leonida Helper", systemImage: "radio") {
            MenuContent(model: model)
        }
    }
}

private struct MenuContent: View {
    let model: AppModel

    var body: some View {
        Text(model.stateLine)
        Text(model.lastSeenLine)
        if model.status.automationDenied {
            Button("Allow Leonida Helper to ask Spotify…") { model.openAutomationSettings() }
        }
        Divider()
        Button("Pair iPad…") { model.pair() }
            .disabled(!model.isServing)
        Button("Forget Paired iPads…") { model.forget() }
            .disabled(model.status.identityProblem != nil)
        Divider()
        Toggle("Open at Login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
        Button("Quit Leonida Helper") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}
