import SwiftUI

/// Tout ce qu'il a à tourner, au même endroit : ses hooks, ses vidéos du Studio, ses vidéos YouTube. La plus urgente en haut.
struct ListeVideos: View {
    @EnvironmentObject var config: Config
    @ObservedObject private var envois = Envois.shared
    @State private var videos: [Video] = []
    @State private var longues: [Longue] = []
    @State private var hooks: [Hook] = []
    @State private var chargement = true
    @State private var erreur: String?
    @State private var aFilmer: Sujet?
    @State private var auMicro: Video?
    @State private var ensuite: Video?          // le micro, juste après la caméra
    @State private var gardees: [String: Int] = [:] // ses prises filmées, pas encore envoyées
    @State private var jeter = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if let e = erreur { mot(e, .orange) }
                    if envois.nRefuses > 0 { refusees } else {
                        if let r = envois.refus { mot(r, .orange) }
                        if !envois.colis.isEmpty { enRoute }
                    }
                    if !hooks.isEmpty { carteHooks }
                    if chargement && videos.isEmpty && hooks.isEmpty { ProgressView().scaleEffect(1.3).padding(.top, 90) }
                    if !chargement && videos.isEmpty && longues.isEmpty && hooks.isEmpty && erreur == nil { mot("Rien à tourner pour l'instant.", .secondary) }
                    ForEach(videos) { carte($0) }
                    if !longues.isEmpty {
                        Text("YouTube").font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
                        ForEach(longues) { carte($0) }
                    }
                    Text(Signature.texte).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 14)
                }
                .padding(.horizontal, 16)
            }
            .background(Color.black)
            .navigationTitle("À tourner")
            .refreshable { await charger() }
            .task { retrouver(); await charger() }
            .onChange(of: phase) { _, p in
                if p == .active { Rappel.enlever(); Task { await charger() } }
                // Il s'en va : même son dernier hook part tout de suite (il pourra toujours le refaire). Un rappel seulement s'il reste quelque chose.
                if p == .background { envois.partir(); if envois.aPartir > 0 { Rappel.poser(envois.aPartir) } }
            }
            .onChange(of: envois.colis.isEmpty) { _, vide in if vide { Task { await charger() } } }
            .onChange(of: envois.lances) { Task { await charger() } }
            .onChange(of: config.ouvrir) { ouvrirDemandee() }
            .fullScreenCover(item: $aFilmer, onDismiss: suite) { s in
                EcranTournage(s, auMicro: versLeMicro(s))
            }
            .fullScreenCover(item: $auMicro, onDismiss: { Task { await charger() } }) { v in EcranMicro(video: v) }
            .fullScreenCover(isPresented: $config.filmer, onDismiss: { config.hook = nil; Task { await charger() } }) { EcranHooks() }
        }
        .tint(.jaune)
    }

    private func versLeMicro(_ s: Sujet) -> (() -> Void)? {
        guard let v = videos.first(where: { $0.projet == s.projet }) else { return nil }
        return { ensuite = v; aFilmer = nil }
    }

    /// La caméra se referme : le micro s'ouvre s'il l'a demandé, sinon la liste se met à jour.
    private func suite() {
        if let v = ensuite { ensuite = nil; auMicro = v } else { Task { await charger() } }
    }

    /// La dernière liste reçue, le temps que la nouvelle arrive (ou sans réseau : il peut filmer quand même).
    private func retrouver() {
        guard videos.isEmpty, longues.isEmpty, hooks.isEmpty else { return }
        let g = API.gardes()
        (videos, longues) = (g.videos, g.longues)
        hooks = g.hooks.filter { !envois.contient($0.projet) }
        compter()
    }

    private func compter() { gardees = Dictionary(uniqueKeysWithValues: Set(videos.map(\.projet) + longues.map(\.projet)).map { ($0, Tournage.gardees($0)) }) }

    private func charger() async {
        compter()
        hooks = ((try? await API.hooks()) ?? hooks).filter { !envois.contient($0.projet) }
        envois.reessayer()
        do { (videos, longues) = try await API.videos(); erreur = nil }
        catch { erreur = API.dire(error) + (error is URLError && !videos.isEmpty ? " Tu peux filmer quand même, tout partira après." : "") }
        chargement = false
        compter()
        ouvrirDemandee()
        #if targetEnvironment(simulator)
        if !Essai.parti, aFilmer == nil {
            if Essai.demande("-tournage") { Essai.parti = true; aFilmer = videos.first { $0.sujet != nil }?.sujet }
            if Essai.demande("-youtube") { Essai.parti = true; aFilmer = longues.first?.sujet }
            if !Essai.parti, Essai.actif, !config.filmer { Essai.parti = true; Task { try? await Task.sleep(nanoseconds: 4_000_000_000); await Essai.finie() } }
        }
        #endif
    }

    /// Jarvis a ouvert l'appli sur une vidéo précise.
    private func ouvrirDemandee() {
        guard let p = config.ouvrir, let s = videos.first(where: { $0.projet == p })?.sujet ?? longues.first(where: { $0.projet == p })?.sujet else { return }
        config.ouvrir = nil
        aFilmer = s
    }

    // MARK: les cartes

    private var carteHooks: some View {
        Button { config.hook = nil; config.filmer = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "video.fill").font(.title2)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Filmer mes hooks").font(.headline)
                    Text(hooks.count > 1 ? "\(hooks.count) phrases, à la suite" : "1 phrase").font(.caption)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold())
            }
            .foregroundStyle(.black)
            .padding(18)
            .background(Color.jaune, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func carte(_ v: Video) -> some View {
        fond {
            Text(v.titre).font(.headline).multilineTextAlignment(.leading)
            if v.sponsor || v.echeance != nil || etat(v) != nil {
                HStack(spacing: 8) {
                    if v.sponsor { Text("Sponsor").font(.caption.bold()).foregroundStyle(.black).padding(.horizontal, 8).padding(.vertical, 3).background(Color.jaune, in: Capsule()) }
                    if let d = v.echeance { Text("avant le \(ListeVideos.jour(d))").font(.caption).foregroundStyle(.secondary) }
                    if let e = etat(v) { Text(e).font(.caption.bold()).foregroundStyle(attend(v.projet) ? .orange : .green) }
                }
            }
            HStack(spacing: 10) {
                if let s = v.sujet { bouton(attend(v.projet) ? "Continuer" : "Filmer", "video.fill", plein: attend(v.projet)) { aFilmer = s } }
                bouton("Micro", "mic.fill") { auMicro = v }
                Spacer(minLength: 0)
                if envois.aMonter.contains(v.projet) { ProgressView() } else if (v.prises.map { $0.camera + $0.voix } ?? 0) > 0, !envois.contient(v.projet), !attend(v.projet) {
                    bouton("Monter", "scissors", plein: true) { envois.monter(v.projet) }
                }
            }
        }
    }

    private func carte(_ l: Longue) -> some View {
        fond {
            Text(l.titre).font(.headline).multilineTextAlignment(.leading)
            Text(envois.contient(l.projet) ? "En route vers Jarvis" : attend(l.projet) ? aEnvoyer(l.projet) : "\(l.lignes.count) phrases, le souffleur te les dit une par une").font(.caption).foregroundStyle(attend(l.projet) ? .orange : .secondary)
            if !envois.contient(l.projet) { bouton(attend(l.projet) ? "Continuer" : "Filmer", "video.fill", plein: attend(l.projet)) { aFilmer = l.sujet } }
        }
    }

    /// Il a filmé, puis il est sorti sans toucher « Envoyer » : ses prises l'attendent.
    private func attend(_ projet: String) -> Bool { (gardees[projet] ?? 0) > 0 }
    private func aEnvoyer(_ projet: String) -> String { let n = gardees[projet] ?? 0; return n > 1 ? "\(n) prises filmées, pas encore envoyées" : "1 prise filmée, pas encore envoyée" }

    /// Ce que Jarvis a déjà pour cette vidéo.
    private func etat(_ v: Video) -> String? {
        if envois.aMonter.contains(v.projet) { return "Zoé commence dès que tout est là" }
        if envois.contient(v.projet) { return "Envoi en cours" }
        if attend(v.projet) { return aEnvoyer(v.projet) }
        guard let p = v.prises, p.camera + p.voix > 0 else { return nil }
        return "✓ " + [p.camera > 0 ? "\(p.camera) prise\(p.camera > 1 ? "s" : "") caméra" : nil, p.voix > 0 ? "\(p.voix) au micro" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private var enRoute: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(envois.colis.count > 1 ? "Envoi vers Jarvis, encore \(envois.colis.count)" : "Envoi vers Jarvis").font(.subheadline.bold())
            ProgressView(value: envois.avance).tint(.jaune)
        }
        .padding(16)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// Jarvis n'a pas voulu d'un fichier (vidéo déjà partie…) : il réessaie, ou il le jette. Jamais effacé tout seul.
    private var refusees: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(envois.refus ?? "Jarvis n'a pas pris \(envois.nRefuses > 1 ? "ces vidéos" : "cette vidéo")").font(.subheadline.bold()).foregroundStyle(.orange)
            HStack(spacing: 10) {
                bouton("Réessayer", "arrow.clockwise") { envois.reessayer() }
                bouton("Jeter", "trash") { jeter = true }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .confirmationDialog(envois.nRefuses > 1 ? "Jeter ces \(envois.nRefuses) vidéos ?" : "Jeter cette vidéo ?", isPresented: $jeter, titleVisibility: .visible) { Button("Jeter", role: .destructive) { envois.jeterLesRefuses() } }
    }

    private func fond<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) { c() }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func bouton(_ s: String, _ image: String, plein: Bool = false, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            Label(s, systemImage: image).font(.subheadline.bold()).foregroundStyle(plein ? .black : .white)
                .padding(.horizontal, 14).frame(height: 42).background(plein ? Color.jaune : Color(white: 0.2), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func mot(_ s: String, _ c: Color) -> some View { Text(s).font(.subheadline).foregroundStyle(c).frame(maxWidth: .infinity, alignment: .leading) }

    static func jour(_ iso: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "fr_FR"); f.dateFormat = "d MMMM"
        if let d = ISO8601DateFormatter().date(from: iso) { return f.string(from: d) }
        let g = DateFormatter(); g.dateFormat = "yyyy-MM-dd"
        if let d = g.date(from: String(iso.prefix(10))) { return f.string(from: d) }
        return iso
    }
}
