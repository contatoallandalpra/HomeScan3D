import SwiftUI

@main
struct HomeScan3DApp: App {
    @StateObject private var store = ProjectStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(.hsAccent)
        }
    }
}

/// Abas do app. A câmera do AR só fica ligada enquanto a aba dela está aberta.
private struct RootView: View {
    private enum Tab { case projects, ar }
    @State private var tab: Tab = .projects

    var body: some View {
        TabView(selection: $tab) {
            HomeView()
                .tabItem { Label("Projetos", systemImage: "square.stack.3d.up") }
                .tag(Tab.projects)
            ARMeasureScreen(active: tab == .ar)
                .tabItem { Label("Medir em AR", systemImage: "arkit") }
                .tag(Tab.ar)
        }
    }
}
