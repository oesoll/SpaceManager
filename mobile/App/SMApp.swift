import SwiftUI

@main
struct SMApp: App {
    @StateObject private var screen = Screen()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(screen)
                .onAppear {
                    // Wired installation can deliver a one-use link without putting it on the clipboard.
                    if screen.client == nil, let value = ProcessInfo.processInfo.environment["SM_MOBILE_INVITE"],
                       let url = URL(string: value) { screen.receive(url) }
                }
                .onOpenURL { screen.receive($0) }
                .overlay {
                    if phase == .background {
                        Color.black.ignoresSafeArea()
                    }
                }
        }
    }
}
