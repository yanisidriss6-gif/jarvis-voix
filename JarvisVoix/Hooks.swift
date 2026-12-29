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
    @State private var hooks: [Hook] = []
    @State private var charge = false
    @State private var i = 0
    @State private var filmes = 0
    @State private var dernier: Dernier?
    @State private var depuis: Date?       // le film tourne vraiment depuis cet instant
    @State private var lance = false
    @State private var erreur: String?
    @State private var avis: String?       // ce clip-là n'est pas bon

    /// Le clip en cours reste à l'écart : il ne rejoint l'envoi qu'une fois fini.
    private static let brouillon = FileManager.default.temporaryDirectory.appendingPathComponent("hook.mov")
    private struct Dernier { let i: Int; let clip: URL }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let e = erreur ?? camera.erreur { probleme(e) }
            else if !charge { ProgressView().tint(.white).scaleEffect(1.4) }
            else if i < hooks.count { tournage(hooks[i]) }
            else { fin }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onCameraCaptureEvent(isEnabled: charge && i < hooks.count) { e in if e.phase == .ended { appuyer() } }
        .onChange(of: camera.filme) { _, f in if f { depuis = Date() } }
        .task { await ouvrir() }
        .onAppear { Veille.tenir("hooks", true) }
        .onDisappear {
            Veille.tenir("hooks", false)
            camera.eteindre()
            envois.partir()
            Task { await API.ping() }
        }
    }

    private func ouvrir() async {
        do { hooks = try await API.hooks() } catch {
            // Pas de réseau : il filme quand même, tout part dès que ça revient.
            hooks = API.gardes().hooks
            if hooks.isEmpty { erreur = API.dire(error); return }
        }
        hooks.removeAll { envois.contient($0.projet) }
        charge = true
        if !hooks.isEmpty { await camera.demarrer() }
        #if targetEnvironment(simulator)
        // Le faux iPhone appuie tout seul : filmer, couper, la suivante ; la 2e est refaite une fois.
        if Essai.actif {
            func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
            await pause(4)
            var refaite = false
            while i < hooks.count {
                appuyer(); await pause(2.5); appuyer(); await pause(2.5)
                if i == 2 && !refaite { refaite = true; refaire(); await pause(2.5) }
            }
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
                        if let a = avis { Alerte(a) }
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 56)
                }
                .overlay(alignment: .bottom) { Group { if !camera.filme { Reglettes(camera: camera) } else if let d = depuis { Chrono(depuis: d) } }.padding(.bottom, 14) }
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
            Button { refaire() } label: { Label("Refaire", systemImage: "arrow.uturn.backward").font(.subheadline.bold()) }
                .opacity(dernier == nil || camera.filme ? 0 : 1)
                .disabled(dernier == nil || camera.filme)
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

    private var fin: some View {
        VStack(spacing: 18) {
            Image(systemName: filmes > 0 ? "checkmark.circle.fill" : "video").font(.system(size: 64)).foregroundStyle(filmes > 0 ? .green : .secondary)
            Text(filmes > 0 ? "\(filmes) hook\(filmes > 1 ? "s" : "") filmé\(filmes > 1 ? "s" : "") 💪" : hooks.isEmpty ? "Aucun hook à filmer pour l'instant" : "Rien de filmé cette fois")
                .font(.title2.bold()).multilineTextAlignment(.center).foregroundStyle(.white)
            if filmes > 0 {
                Text("Chacun va dans sa vidéo tout seul, et elle part à son heure.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 30)
            }
            if dernier != nil {
                Button { refaire() } label: { Label("Refaire le dernier", systemImage: "arrow.uturn.backward").font(.subheadline.bold()) }.foregroundStyle(.white)
            }
            if let r = envois.refus {
                Text(r).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center).padding(.horizontal, 30)
            }
            if !envois.colis.isEmpty {
                HStack(spacing: 10) { ProgressView().tint(.white); Text(envois.colis.count > 1 ? "Encore \(envois.colis.count) à envoyer, garde l'appli ouverte" : "Le dernier part, garde l'appli ouverte") }.foregroundStyle(.white)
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
            try? await Task.sleep(nanoseconds: 6_000_000_000)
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
