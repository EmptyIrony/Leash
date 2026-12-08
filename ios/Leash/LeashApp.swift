#if os(iOS)
import SwiftUI

@main
struct LeashApp: App {
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Notification actions can start the app in the background before any scene: keep the delegate in place.
        LocalNotifier.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.open($0) }
                .onChange(of: scenePhase, initial: true) { _, phase in model.scenePhaseChanged(phase) }
                .tint(.accentColor)
        }
    }
}
#endif
