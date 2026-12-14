import SwiftUI
import RoomPlan

struct HomeView: View {
    @EnvironmentObject private var store: ProjectStore

    @State private var session = ScanSession()
    @State private var showingScanner = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("HomeScan3D")
                .toolbar { toolbar }
                .safeAreaInset(edge: .bottom) {
                    Text(Self.versionText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
        }
        .fullScreenCover(isPresented: $showingScanner, onDismiss: {
            // Desliga a câmera/LiDAR ao sair do scanner. Os próximos cômodos
            // entram numa sessão nova, porque o alinhamento foi perdido.
            session.end()
            session = ScanSession()
        }) {
            ScanScreen(session: session)
                .environmentObject(store)
        }
    }

    // MARK: - Conteúdo

    @ViewBuilder
    private var content: some View {
        if !RoomCaptureSession.isSupported {
            ContentUnavailableView {
                Label("Aparelho sem LiDAR", systemImage: "exclamationmark.triangle")
            } description: {
                Text("O RoomPlan precisa de um iPhone ou iPad Pro com LiDAR.")
            } actions: {
                sampleLink
            }
        } else if store.rooms.isEmpty {
            ContentUnavailableView {
                Label("Nenhum cômodo ainda", systemImage: "cube.transparent")
            } description: {
                Text("Toque na câmera para escanear. Para juntar os cômodos numa casa, escaneie todos em sequência sem sair do scanner, usando \"Próximo cômodo\".")
            } actions: {
                sampleLink
            }
        } else {
            roomList
        }
    }

    private var sampleLink: some View {
        NavigationLink {
            ScanResultView(subject: .sample)
        } label: {
            Label("Ver apartamento de exemplo", systemImage: "building.2")
        }
        .buttonStyle(.borderedProminent)
    }

    private var roomList: some View {
        List {
            ForEach(store.sessionGroups) { group in
                Section {
                    ForEach(group.rooms) { item in
                        NavigationLink {
                            ScanResultView(subject: .room(item))
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.body)
                                Text(store.summary(for: item)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) { store.delete(ids: [item.id]) } label: { Label("Apagar", systemImage: "trash") }
                        }
                    }
                    .onDelete { offsets in
                        store.delete(ids: offsets.map { group.rooms[$0].id })
                    }

                    if group.rooms.count >= 2 {
                        NavigationLink {
                            ScanResultView(subject: .house(group))
                        } label: {
                            Label(store.houseName(for: group.id) ?? "Montar casa com \(group.rooms.count) cômodos",
                                  systemImage: "house.fill")
                        }
                    }
                } header: {
                    Text(header(for: group))
                }
            }

            Section {
                NavigationLink {
                    ScanResultView(subject: .sample)
                } label: {
                    Label("Apartamento de exemplo", systemImage: "building.2")
                }
            } footer: {
                Text("Mostra o 3D, a planta e as exportações com um apartamento pronto.")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button { showingScanner = true } label: {
                Label("Escanear", systemImage: "camera.viewfinder")
            }
            .disabled(!RoomCaptureSession.isSupported)
        }
    }

    // MARK: - Textos

    /// "Versão 1.0 (build 12) · 14/12/2026 00:50", lido do Info.plist gerado no build.
    private static let versionText: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let date = (info["HSBuildDate"] as? String) ?? ""
        var text = "Versão \(version) (build \(build))"
        if !date.isEmpty { text += " · " + date }
        return text
    }()

    private func header(for group: SessionGroup) -> String {
        "Sessão de " + group.date.formatted(date: .abbreviated, time: .shortened)
    }
}
