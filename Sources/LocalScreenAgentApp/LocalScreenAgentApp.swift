import SwiftUI

@main
struct LocalScreenAgentApp: App {
    @StateObject private var settingsStore = AppSettingsStore()
    @StateObject private var chatModel = ChatViewModel()
    @StateObject private var permissionStatus = PermissionStatusStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settingsStore)
                .environmentObject(chatModel)
                .environmentObject(permissionStatus)
                .frame(minWidth: 760, minHeight: 560)
        }
        .windowStyle(.titleBar)
    }
}
