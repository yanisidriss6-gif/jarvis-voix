import SwiftUI
import UIKit

/// L'écran « voix off » façon CapCut : fond noir, le texte, l'onde de sa voix, un gros bouton.
/// Il reste appuyé pour parler, il lâche = prise. Pas de caméra, rien qui fait « filmer ».
struct EcranMicro: View {
    let video: Video
    @Environment(\.dismiss) private var fermer
    @StateObject private var enr: Enregistreur
    @StateObject private var prompteur = Prompteur()
    @State private var vitesse: Double = 3
    @State private var appui = false
    @State private var envoi: String?          // texte de l'envoi en cours
    @State private var fini: (attendHook: Bool, ok: Bool)?
    @State private var confirmerEffacer = false

    init(video: Video) {
        self.video = video
        _enr = StateObject(wrappedValue: Enregistreur(projet: video.projet))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                barreHaut
                ZStack(alignment: .top) {
                    TextePrompteur(texte: video.script, prompteur: prompteur)
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24).allowsHitTesting(false)
                }
                Onde(niveaux: enr.niveaux, actif: enr.enCours).frame(height: 54).padding(.horizontal, 20)
                frise.frame(height: 40).padding(.horizontal, 16).padding(.top, 8)
                barreBas.padding(.top, 10).padding(.bottom, 8)
            }
            if let t = envoi { voile(t) }
            if let f = fini { resultat(f) }
        }
        .statusBarHidden(true)
        .task { _ = await enr.preparer(); if let y = enr.prises.last?.y0 { prompteur.aller(y) } }
        .onDisappear { prompteur.defiler(false); enr.liberer() }
        .alert("Oups", isPresented: Binding(get: { enr.erreur != nil }, set: { if !$0 { enr.erreur = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(enr.erreur ?? "") }
        .confirmationDialog("Effacer toutes tes prises ?", isPresented: $confirmerEffacer, titleVisibility: .visible) {
            Button("Tout effacer", role: .destructive) { enr.toutEffacer(); prompteur.aller(0) }
        }
    }

    private var barreHaut: some View {
        HStack {
            Button { fermer() } label: { Image(systemName: "xmark").font(.title3.bold()).padding(10) }
            Spacer()
            Text(etat).font(.subheadline.bold()).foregroundStyle(enr.enCours ? .red : .secondary).monospacedDigit()
            Spacer()
            HStack(spacing: 6) {
                Button { vitesse = max(1, vitesse - 1); prompteur.vitesse = vitesse } label: { Image(systemName: "tortoise.fill") }
                Text("\(Int(vitesse))").font(.subheadline.bold()).frame(width: 18)
                Button { vitesse = min(8, vitesse + 1); prompteur.vitesse = vitesse } label: { Image(systemName: "hare.fill") }
            }
            .padding(.trailing, 8)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
    }

    private var etat: String {
        if enr.enCours { return String(format: "● Prise %d · %.1f s", enr.prises.count + 1, enr.dureeEnCours) }
        if enr.prises.isEmpty { return "Reste appuyé pour parler" }
        return "\(enr.prises.count) prise\(enr.prises.count > 1 ? "s" : "") · total \(Int(enr.prises.reduce(0) { $0 + $1.duree })) s"
    }

    /// Une prise = un bloc jaune (toucher = réécouter), comme la timeline de CapCut.
    private var frise: some View {
        ScrollViewReader { lecteur in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(enr.prises.enumerated()), id: \.element.id) { i, p in
                        Button { enr.ecouter(p) } label: {
                            Text("\(i + 1)")
                                .font(.caption.bold()).foregroundStyle(.black)
                                .frame(width: max(28, min(140, p.duree * 12)), height: 34)
                                .background(Color.yellow, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .id(p.id)
                    }
                    if enr.enCours {
                        RoundedRectangle(cornerRadius: 6).fill(Color.red).frame(width: max(28, min(140, enr.dureeEnCours * 12)), height: 34).id("encours")
                    }
                }
            }
            .onChange(of: enr.prises.count) { _ in if let d = enr.prises.last { withAnimation { lecteur.scrollTo(d.id, anchor: .trailing) } } }
        }
    }

    private var barreBas: some View {
        HStack {
            Button {
                if let y = enr.refaireDerniere() { prompteur.aller(y) }
            } label: { Label("Refaire", systemImage: "arrow.uturn.backward").font(.subheadline.bold()) }
            .disabled(enr.prises.isEmpty || enr.enCours)
            .frame(maxWidth: .infinity)
            .contextMenu { Button("Tout effacer", role: .destructive) { confirmerEffacer = true } }

            boutonMicro

            Button { Task { await envoyer() } } label: {
                Label("Envoyer", systemImage: "checkmark").font(.subheadline.bold())
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(enr.prises.isEmpty ? Color.gray.opacity(0.3) : Color.green, in: Capsule())
            }
            .disabled(enr.prises.isEmpty || enr.enCours)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(.white)
    }

    private var boutonMicro: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.9), lineWidth: 4).frame(width: 88, height: 88)
            Circle().fill(Color.red).frame(width: appui ? 58 : 72, height: appui ? 58 : 72)
            Image(systemName: "mic.fill").font(.system(size: appui ? 22 : 28, weight: .bold)).foregroundStyle(.white)
        }
        .animation(.spring(response: 0.25), value: appui)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !appui, envoi == nil else { return }
                    appui = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    enr.demarrer(y0: prompteur.position)
                    // Le texte part après un court instant (le temps de prendre sa respiration).
                    DispatchQueue.main.asyncAfter(deadline: .now() + (enr.prises.isEmpty ? 0.4 : 0.3)) {
                        if enr.enCours { prompteur.defiler(true) }
                    }
                }
                .onEnded { _ in
                    guard appui else { return }
                    appui = false
                    prompteur.defiler(false)
                    enr.arreter()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
        )
        .accessibilityLabel("Reste appuyé pour parler")
    }

    private func envoyer() async {
        envoi = "Envoi…"
        do {
            let hook = try await API.envoyer(projet: video.projet, envoi: enr.envoi, fichiers: enr.fichiers) { i, n in
                Task { @MainActor in envoi = n > 1 ? "Envoi de tes prises… \(i)/\(n)" : "Envoi…" }
            }
            enr.toutEffacer()
            envoi = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            fini = (hook, true)
        } catch {
            envoi = nil
            enr.erreur = "Envoi coupé (tes prises sont gardées, retouche « Envoyer ») : \(error.localizedDescription)"
        }
    }

    private func voile(_ t: String) -> some View {
        ZStack {
            Color.black.opacity(0.75).ignoresSafeArea()
            VStack(spacing: 14) { ProgressView().tint(.white).scaleEffect(1.4); Text(t).font(.headline).foregroundStyle(.white) }
        }
    }

    private func resultat(_ f: (attendHook: Bool, ok: Bool)) -> some View {
        ZStack {
            Color.black.opacity(0.9).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(.green)
                Text(f.attendHook ? "Reçu ✓\nAjoute ton hook dans Jarvis" : "Reçu ✓\nLance le montage dans Jarvis quand tout y est")
                    .font(.title3.bold()).multilineTextAlignment(.center).foregroundStyle(.white)
                if f.attendHook {
                    Button {
                        let p = video.projet.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? video.projet
                        if let u = URL(string: "\(Config.shared.adresse)/?vue=studio&carte=\(p)") { UIApplication.shared.open(u) }
                        fermer()
                    } label: { Text("Ajouter le hook").font(.headline).padding(.horizontal, 22).padding(.vertical, 12).background(Color.yellow, in: Capsule()).foregroundStyle(.black) }
                }
                Button("Fermer") { fermer() }.foregroundStyle(.white)
            }
        }
    }
}

/// L'onde de sa voix en direct (rouge pendant qu'il parle).
struct Onde: View {
    let niveaux: [Float]
    let actif: Bool

    var body: some View {
        GeometryReader { g in
            HStack(alignment: .center, spacing: 3) {
                ForEach(Array(niveaux.enumerated()), id: \.offset) { _, v in
                    Capsule()
                        .fill(actif ? Color.red : Color.white.opacity(0.25))
                        .frame(width: max(2, (g.size.width - CGFloat(niveaux.count - 1) * 3) / CGFloat(niveaux.count)),
                               height: max(4, CGFloat(v) * g.size.height))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
