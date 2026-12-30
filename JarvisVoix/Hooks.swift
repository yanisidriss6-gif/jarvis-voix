import AVKit
import SwiftUI
import UIKit

/// Une vidéo automatique qui attend son hook : la phrase à dire, et sa vidéo.
struct Hook: Codable, Identifiable, Hashable {
    let projet: String
    let titre: String
    let phrase: String
    var id: String { projet }
}

/// Filmer ses hooks à la suite : la phrase en haut, juste sous l'objectif, un seul bouton. Il coupe, la suivante est déjà là,
/// et le clip part tout seul dans SA vidéo. Rien à importer, rien à choisir.
struct EcranHooks: View {
    @Environment(\.dismiss) private var fermer
    @StateObject private var camera = Camera()
    @ObservedObject private var envois = Envois.shared
    @ObservedObject private var config = Config.shared
    @State private var hooks: [Hook] = []
    @State private var attendus: Set<String> = [] // les vidéos qui attendent encore leur hook ; une autre, c'est qu'il refait le sien
    @State private var charge = false
    @State private var i = 0
    @State private var filmes = 0
    @State private var dernier: Dernier?
    @State private var depuis: Date?       // le film tourne vraiment depuis cet instant
    @State private var lance = false
    @State private var erreur: String?
    @State private var avis: String?       // ce clip-là n'est pas bon
    @State private var feuille: Feuille?   // ce qu'il regarde

    /// Le clip en cours reste à l'écart : il ne rejoint l'envoi qu'une fois fini.
    private static let brouillon = FileManager.default.temporaryDirectory.appendingPathComponent("hook.mov")
    private struct Dernier { let i: Int; let clip: URL }
    private enum Feuille: Identifiable {
        case video(Hook), clip(URL)
        var id: String { switch self { case .video(let h): return h.projet; case .clip(let u): return u.path } }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let e = erreur ?? camera.erreur { probleme(e) }
            else if !charge { attente }
            else if i < hooks.count { tournage(hooks[i]) }
            else { fin }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onCameraCaptureEvent(isEnabled: boutonActif) { e in if e.phase == .ended { appuyer() } }
        .onChange(of: camera.filme) { _, f in if f { depuis = Date() } }
        .onChange(of: envois.colis) { oublierParti() }
        .sheet(item: $feuille) { f in regarder(f) }
        .task { await ouvrir() }
        .onChange(of: config.hook) { changer() }
        .onAppear { Veille.tenir("hooks", true) }
        .onDisappear {
            Veille.tenir("hooks", false)
            camera.eteindre()
            envois.partir()
            Task { await API.ping() }
        }
    }

    /// Le temps que la liste arrive : il peut toujours refermer.
    private var attente: some View {
        ProgressView().tint(.white).scaleEffect(1.4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                Button { fermer() } label: { Image(systemName: "xmark").font(.headline.bold()).foregroundStyle(.white).padding(12) }
                    .padding(.horizontal, 14).padding(.top, 8).accessibilityLabel("Fermer")
            }
    }

    /// Le bouton photo de l'iPhone filme aussi, sauf pendant qu'il regarde une vidéo.
    private var boutonActif: Bool { charge && feuille == nil && i < hooks.count }
    /// Rien à refaire pour l'instant.
    private var rienARefaire: Bool { dernier == nil || camera.filme }

    @ViewBuilder private func regarder(_ f: Feuille) -> some View {
        switch f {
        case .video(let h): VoirVideo(hook: h) { passer() }
        case .clip(let u): RevoirClip(clip: u) { refaire() }
        }
    }

    /// Il a quitté l'appli un instant : son dernier hook est parti sans attendre, il n'est plus sur l'iPhone.
    private func oublierParti() {
        guard let d = dernier, feuille == nil else { return }
        let nom = d.clip.lastPathComponent
        let restent = envois.colis.map { $0.url.lastPathComponent }
        if !restent.contains(nom) { dernier = nil }
    }

    /// Il a laissé cet écran ouvert, et il touche « Filmer mon hook » sur une autre vidéo dans Jarvis.
    private func changer() {
        guard config.hook != nil, charge, !camera.filme, !lance else { return }
        Task {
            envois.partir()
            await lister()
            if !hooks.isEmpty { await camera.demarrer() }
        }
    }

    /// Ses hooks à filmer, dans l'ordre de son écran. Celui de la vidéo qu'il regardait passe en premier, même s'il en a déjà un : il le refait.
    private func lister() async {
        let voulu = config.hook
        var l: [Hook]
        do { l = try await API.hooks() } catch {
            // Pas de réseau : il filme quand même, tout part dès que ça revient.
            l = API.gardes().hooks
            if l.isEmpty, (voulu?.phrase ?? "").isEmpty { erreur = API.dire(error); return }
        }
        l.removeAll { envois.contient($0.projet) }
        attendus = Set(l.map(\.projet))
        if let v = voulu {
            if let k = l.firstIndex(where: { $0.projet == v.projet }) { let h = l.remove(at: k); l.insert(h, at: 0) } else if !v.phrase.isEmpty { l.insert(v, at: 0) }
        }
        config.hook = nil // servi : le même bouton, touché une deuxième fois, compte encore
        dernier = nil
        feuille = nil
        avis = nil
        i = 0
        hooks = l
        charge = true
    }

    private func ouvrir() async {
        // La caméra s'allume pendant que la liste arrive : il n'attend pas l'une après l'autre.
        let allumee = Task { await camera.demarrer() }
        await lister()
        await allumee.value
        if hooks.isEmpty { camera.eteindre() }
        #if targetEnvironment(simulator)
        // Le faux iPhone appuie tout seul : filmer, couper, la suivante ; la 2e est refaite une fois.
        if Essai.actif {
            func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
            func voir(_ f: Feuille) async { let n = Essai.vues; feuille = f; await Essai.jusqua { Essai.vues > n }; await pause(1); feuille = nil; await pause(1.5) }
            await pause(3)
            if let h = hooks.first, attendus.contains(h.projet) { await voir(.video(h)) }
            var refaite = false, coupee = false, tours = 0
            while i < hooks.count, tours < 7 {
                tours += 1
                await Essai.jusqua { camera.prete }
                appuyer(); await Essai.jusqua { camera.filme }; await pause(2.5)
                let n = filmes
                // Un appel au milieu de la deuxième phrase : elle ne part pas, il la redit.
                if i == 1, !coupee { coupee = true; camera.interrompre(); await Essai.jusqua { avis != nil }; await API.noter(["coupee": avis ?? "", "filmes": filmes - n]); await pause(2); continue }
                appuyer(); await Essai.jusqua { filmes > n }; await pause(1.5)
                if i == 1, let d = dernier { await voir(.clip(d.clip)) }
                if i == 2 && !refaite { refaite = true; refaire(); await pause(2.5) }
            }
            await Essai.jusqua(120) { envois.colis.isEmpty } // le dernier part tout seul, quelques secondes après
            await pause(2)
            await Essai.finie()
        }
        #endif
    }

    // MARK: le tournage

    private func tournage(_ h: Hook) -> some View {
        VStack(spacing: 0) {
            CadreCamera(camera: camera)
                .aspectRatio(9 / 16, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(alignment: .top) {
                    VStack(spacing: 10) {
                        Text(Suivi.colle(h.phrase))
                            .font(.system(size: 29, weight: .heavy))
                            .minimumScaleFactor(0.7)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .accessibilityIdentifier("phrase")
                        if !camera.filme, attendus.contains(h.projet) {
                            Button { feuille = .video(h) } label: {
                                Label("Voir la vidéo", systemImage: "play.fill").font(.footnote.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 14).frame(height: 38).background(.black.opacity(0.5), in: Capsule())
                            }
                        }
                        if let a = avis { Alerte(a) }
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 56)
                }
                .overlay(alignment: .bottom) { Group { if camera.filme { if let d = depuis { Chrono(depuis: d) } } else if lance { Patience() } else { Reglettes(camera: camera) } }.padding(.bottom, 14) }
                .layoutPriority(1)
            Spacer(minLength: 0)
            barre
        }
        .overlay(alignment: .top) { entete }
        .ignoresSafeArea(edges: .top)
    }

    private var entete: some View {
        HStack {
            Button { fermer() } label: {
                Image(systemName: "xmark").font(.headline.bold()).foregroundStyle(.white).padding(12)
            }
            .disabled(camera.filme)
            .accessibilityLabel("Fermer")
            Spacer()
            Text("\(i + 1) / \(hooks.count)").font(.headline.bold()).monospacedDigit().foregroundStyle(.white).padding(12)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private var barre: some View {
        HStack {
            HStack(spacing: 10) {
                if let d = dernier { Vignette(clip: d.clip) { feuille = .clip(d.clip) } }
                Button { refaire() } label: { Label("Refaire", systemImage: "arrow.uturn.backward").font(.subheadline.bold()).lineLimit(1).fixedSize() }
            }
            .opacity(rienARefaire ? 0 : 1)
            .disabled(rienARefaire)
            .frame(maxWidth: .infinity)

            BoutonFilmer(filme: camera.filme, pret: camera.prete) { appuyer() }

            Button { passer() } label: { Label("Passer", systemImage: "forward.end").font(.subheadline.bold()) }
                .opacity(camera.filme ? 0 : 1)
                .disabled(camera.filme)
                .frame(maxWidth: .infinity)
        }
        .foregroundStyle(.white)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private func appuyer() {
        if camera.filme {
            if let d = depuis, Date().timeIntervalSince(d) < 0.6 { return } // deux appuis trop vite : il filme, on ne coupe pas
            camera.couper()
            return
        }
        guard i < hooks.count, !lance, camera.prete else { return }
        guard Essai.actif || Place.libre > 700_000_000 else { avis = "Il n'y a presque plus de place sur l'iPhone : libère un peu de place"; return }
        lance = true
        avis = nil
        let h = hooks[i], n = i, le = Envois.maintenant
        // Il passe à la phrase suivante : celle d'avant lui va, elle part.
        dernier = nil
        envois.partir()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        camera.filmer(vers: EcranHooks.brouillon) { clip in
            let debut = depuis ?? Date()
            depuis = nil
            lance = false
            // Un appel, une autre appli : la phrase n'est pas entière. Elle ne part pas, il la redit.
            if camera.interrompue { avis = "Ta phrase a été coupée, redis-la"; return }
            // Un appui par erreur n'est pas un hook.
            if clip != nil, Date().timeIntervalSince(debut) <= 1.2, !Essai.actif { return }
            guard let clip, let range = try? envois.confier(clip, .hook, h.projet, le: le) else { avis = "Ce clip n'a pas pu s'enregistrer, refais-le"; return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            camera.bilan { b in UserDefaults.standard.set(b, forKey: "bilan") }
            dernier = Dernier(i: n, clip: range)
            filmes += 1
            i = n + 1
            envois.partir(sauf: range)
        }
    }

    private func refaire() {
        guard let d = dernier else { return }
        envois.effacer(d.clip)
        dernier = nil
        filmes -= 1
        i = d.i
    }

    private func passer() {
        dernier = nil
        envois.partir()
        i += 1
    }

    // MARK: la fin

    private var resultat: String {
        if filmes == 0 { return hooks.isEmpty ? "Aucun hook à filmer pour l'instant" : "Rien de filmé cette fois" }
        return filmes == 1 ? "1 hook filmé 💪" : "\(filmes) hooks filmés 💪"
    }

    private var enRoute: String {
        let n = envois.colis.count
        return n > 1 ? "Encore \(n) à envoyer, garde l'appli ouverte" : "Le dernier part, garde l'appli ouverte"
    }

    private var fin: some View {
        VStack(spacing: 18) {
            Image(systemName: filmes > 0 ? "checkmark.circle.fill" : "video").font(.system(size: 64)).foregroundStyle(filmes > 0 ? .green : .secondary)
            Text(resultat)
                .font(.title2.bold()).multilineTextAlignment(.center).foregroundStyle(.white)
            if filmes > 0 {
                Text(filmes > 1 ? "Chacun va dans sa vidéo tout seul, et elle part à son heure." : "Il va dans sa vidéo tout seul, et elle part à son heure.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 30)
            }
            if let d = dernier {
                HStack(spacing: 14) {
                    Vignette(clip: d.clip) { feuille = .clip(d.clip) }
                    Button { refaire() } label: { Label("Refaire le dernier", systemImage: "arrow.uturn.backward").font(.subheadline.bold()) }.foregroundStyle(.white)
                }
            }
            if let r = envois.refus ?? envois.panne {
                Text(r).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center).padding(.horizontal, 30)
            }
            if !envois.colis.isEmpty {
                HStack(spacing: 10) { ProgressView().tint(.white); Text(enRoute) }.foregroundStyle(.white)
            } else if filmes > 0 {
                Label("Tout est arrivé", systemImage: "checkmark").font(.headline).foregroundStyle(.green).accessibilityIdentifier("arrive")
            }
            Button { fermer() } label: {
                Text("Fermer").font(.headline).padding(.horizontal, 26).padding(.vertical, 12).background(Color.jaune, in: Capsule()).foregroundStyle(.black)
            }
            .padding(.top, 6)
        }
        // Quelques secondes pour refaire le dernier, puis il part aussi.
        .task {
            if filmes > 0 { Rappel.permettre() }
            var reste = 6 // il le regarde : on attend qu'il ait fini
            while reste > 0 { try? await Task.sleep(nanoseconds: 1_000_000_000); if Task.isCancelled { return }; if feuille == nil { reste -= 1 } }
            guard i >= hooks.count else { return }
            dernier = nil
            envois.partir()
        }
    }

    private func probleme(_ t: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 48)).foregroundStyle(.orange)
            Text(t).multilineTextAlignment(.center).foregroundStyle(.white).padding(.horizontal, 30)
            Button("Fermer") { fermer() }.font(.headline).foregroundStyle(Color.jaune)
        }
    }
}
