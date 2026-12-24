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
    @StateObject private var router = AppRouter()

    var body: some View {
        TabView(selection: $router.tab) {
            HomeView()
                .tabItem { Label("Projetos", systemImage: "square.stack.3d.up") }
                .tag(AppRouter.Tab.projects)
            ARMeasureScreen(active: router.tab == .ar)
                .tabItem { Label("Medir em AR", systemImage: "arkit") }
                .tag(AppRouter.Tab.ar)
        }
        .environmentObject(router)
    }
}

/// Aba aberta e o projeto que outra tela pediu para abrir em AR.
@MainActor
final class AppRouter: ObservableObject {
    enum Tab { case projects, ar }
    @Published var tab: Tab = .projects
    @Published var arRequest: ARProject?

    func openInAR(_ project: ARProject) {
        arRequest = project
        tab = .ar
    }
}

/// Projeto que pode ser aberto na aba "Medir em AR".
enum ARProject: Equatable {
    case room(UUID), house(UUID), manual(UUID)

    var id: UUID {
        switch self { case .room(let id), .house(let id), .manual(let id): return id }
    }
}
