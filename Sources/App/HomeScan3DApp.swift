import SwiftUI

@main
struct HomeScan3DApp: App {
    @StateObject private var store = ProjectStore()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
        }
    }
}
