import SwiftUI

/// Les vidéos qui attendent sa voix, la plus urgente en haut. Un tap = le micro.
struct ListeVideos: View {
    @EnvironmentObject var config: Config
    @State private var videos: [Video] = []
    @State private var chargement = true
    @State private var erreur: String?
    @State private var choisie: Video?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            List {
                if let e = erreur {
                    Text(e).foregroundStyle(.orange)
                }
                if !chargement && videos.isEmpty && erreur == nil {
                    Text("Aucun script à enregistrer pour l'instant.").foregroundStyle(.secondary)
                }
                ForEach(videos) { v in
                    Button { choisie = v } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "mic.fill").font(.title2).foregroundStyle(.yellow)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(v.titre).font(.headline).foregroundStyle(.primary)
                                HStack(spacing: 8) {
                                    if v.sponsor { Text("Sponsor").font(.caption.bold()).foregroundStyle(.black).padding(.horizontal, 6).padding(.vertical, 2).background(Color.yellow, in: Capsule()) }
                                    if let d = v.echeance { Text("avant le \(ListeVideos.jour(d))").font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
                Section {
                    Text(Signature.texte).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("À enregistrer")
            .refreshable { await charger() }
            .task { await charger() }
            .onChange(of: phase) { p in if p == .active { Task { await charger() } } }
            .fullScreenCover(item: $choisie, onDismiss: { Task { await charger() } }) { v in
                EcranMicro(video: v)
            }
        }
    }

    private func charger() async {
        do { videos = try await API.videos(); erreur = nil }
        catch { erreur = error.localizedDescription }
        chargement = false
    }

    static func jour(_ iso: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "fr_FR"); f.dateFormat = "d MMMM"
        if let d = ISO8601DateFormatter().date(from: iso) { return f.string(from: d) }
        let g = DateFormatter(); g.dateFormat = "yyyy-MM-dd"
        if let d = g.date(from: String(iso.prefix(10))) { return f.string(from: d) }
        return iso
    }
}
