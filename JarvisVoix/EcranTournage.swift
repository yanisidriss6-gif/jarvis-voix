import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// Filmer une vidéo du Studio (debout) ou une vidéo YouTube (couchée). Le script est déjà là, il n'a rien à recopier :
/// caméra avant, il le lit sous l'objectif et le texte suit sa voix ; caméra arrière, le souffleur le lui dit à l'oreille.
struct EcranTournage: View {
    @StateObject private var t: Tournage
    private let auMicro: (() -> Void)?

    init(_ s: Sujet, auMicro: (() -> Void)? = nil) {
        _t = StateObject(wrappedValue: Tournage(s))
        self.auMicro = auMicro
    }

    var body: some View { SceneTournage(t: t, camera: t.camera, souffleur: t.souffleur, auMicro: auMicro) }
}

private struct SceneTournage: View {
    @ObservedObject var t: Tournage
    @ObservedObject var camera: Camera
    @ObservedObject var souffleur: Souffleur
    let auMicro: (() -> Void)?

    @Environment(\.dismiss) private var fermer
    @AppStorage("texteTaille") private var taille = 30.0
    @AppStorage("texteTailleCouchee") private var tailleCouchee = 38.0
    @State private var aVoir: PriseFilmee?
    @State private var texteOuvert = false

    private var couchee: Bool { t.sujet.youtube }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let e = camera.erreur { probleme(e) } else if couchee { allongee } else { debout }
            if let p = t.parti { Depart(sujet: t.sujet, prises: p.prises, dites: p.dites, auMicro: auMicro) { fermer() } }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onCameraCaptureEvent(isEnabled: t.parti == nil && aVoir == nil) { e in if e.phase == .ended { t.appuyer() } }
        .onAppear { if couchee { Orientation.mettre(.landscapeRight) } }
        .task { await t.ouvrir() }
        #if targetEnvironment(simulator)
        .onChange(of: t.feuille) { _, n in texteOuvert = n == 1; aVoir = n == 2 ? t.prises.first : nil }
        #endif
        .onDisappear { t.fermer(); Orientation.mettre(.portrait) }
        .sheet(item: $aVoir) { p in Revoir(fichier: t.url(p)) { t.supprimer(p); aVoir = nil } }
        .sheet(isPresented: $texteOuvert) { ReglerTexte(taille: couchee ? $tailleCouchee : $taille, dictee: t.ecoute.reconnait).presentationDetents([.height(270)]) }
    }

    // MARK: debout (ses facecams)

    private var debout: some View {
        VStack(spacing: 0) {
            CadreCamera(camera: camera)
                .aspectRatio(9 / 16, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(alignment: .top) {
                    VStack(spacing: 10) {
                        if t.souffle { dictee } else { texte(hauteur: 214) }
                        if let e = t.erreur { Alerte(e) }
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 56)
                }
                .overlay(alignment: .bottom) { Group { if let d = t.depuis { Chrono(depuis: d) } else { reglages } }.padding(.bottom, 14) } // en bas : loin de ses yeux
                .layoutPriority(1)
            Spacer(minLength: 0)
            HStack {
                refaire.frame(maxWidth: .infinity)
                BoutonFilmer(filme: t.enregistre, pret: camera.prete && !t.occupe) { t.appuyer() }
                envoyer.frame(maxWidth: .infinity)
            }
            .foregroundStyle(.white)
            .padding(.top, 12)
            .padding(.bottom, 10)
        }
        .overlay(alignment: .top) {
            HStack { croix; Spacer(); if !t.souffle { lettres } }.padding(.horizontal, 14).padding(.top, 8)
        }
        .ignoresSafeArea(edges: .top)
    }

    // MARK: couché (ses vidéos YouTube)

    private var allongee: some View {
        GeometryReader { g in
            let h = g.size.height, l = max(0, min(h * 16 / 9, g.size.width - 128))
            HStack(spacing: 0) {
                CadreCamera(camera: camera)
                    .frame(width: l, height: h)
                    .clipped()
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 10) {
                            if t.souffle { dictee.frame(maxWidth: 420) } else { texte(hauteur: max(120, h - 40)).frame(width: 330) }
                            if let e = t.erreur { Alerte(e) }
                        }
                        .padding(.leading, 62)
                        .padding(.top, 20)
                    }
                    .overlay(alignment: .bottom) { if !t.enregistre { reglages.padding(.bottom, 14).padding(.leading, t.souffle ? 0 : 380) } }
                VStack(spacing: 14) {
                    HStack { if !t.souffle { lettres }; Spacer(minLength: 0); croix }
                    Spacer(minLength: 0)
                    if let d = t.depuis { Chrono(depuis: d) }
                    BoutonFilmer(filme: t.enregistre, pret: camera.prete && !t.occupe) { t.appuyer() }
                    Spacer(minLength: 0)
                    envoyer
                    refaire
                }
                .foregroundStyle(.white)
                .padding(.vertical, 16)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
            }
        }
        .ignoresSafeArea()
    }

    // MARK: ce qu'il lit, ce qu'il entend

    private func texte(hauteur h: CGFloat) -> some View {
        TexteQuiSuit(suivi: t.suivi, taille: couchee ? tailleCouchee : taille, hauteur: h)
            .frame(height: h)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: min(0.2, VueTexte.fondu / max(h, 1))), .init(color: .black, location: 0.8), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var dictee: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(couleur).frame(width: 12, height: 12)
                Text(etat).font(.subheadline.bold())
                Spacer(minLength: 8)
                Text("\(min(souffleur.i + 1, souffleur.phrases.count)) / \(souffleur.phrases.count)").font(.subheadline.bold()).monospacedDigit().foregroundStyle(.white.opacity(0.7))
            }
            if souffleur.phrases.indices.contains(souffleur.i) {
                Text(souffleur.phrases[souffleur.i].texte).font(.system(size: couchee ? 26 : 22, weight: .heavy)).fixedSize(horizontal: false, vertical: true)
            }
            if !t.enregistre {
                if t.prises.isEmpty {
                    Text(Oreillette.branchee ? "AirPod connecté. Appuie, installe-toi : une voix te dit chaque phrase, tu la répètes." : "Mets un AirPod : une voix te dira chaque phrase à l'oreille. Sans lui, elle sort de l'iPhone et Zoé la coupe au montage.")
                        .font(.footnote).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                }
                if couchee, Place.minutes(camera.reglages) < 45 { Text("Plus que \(Place.minutes(camera.reglages)) min de place sur l'iPhone").font(.footnote.bold()).foregroundStyle(.orange) }
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var etat: String {
        switch souffleur.etat {
        case .pret: return "Le souffleur"
        case .dit: return "Écoute…"
        case .ecoute: return "À toi"
        case .attend: return "Dis « go »"
        case .fini: return "C'est dans la boîte"
        }
    }
    private var couleur: Color {
        switch souffleur.etat { case .dit: return .blue; case .ecoute: return .green; case .attend: return .jaune; default: return .gray }
    }

    // MARK: autour

    private var reglages: some View {
        VStack(spacing: 10) {
            if !t.prises.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(t.prises.enumerated()), id: \.element.id) { n, p in
                            Button { aVoir = p } label: {
                                Label("\(n + 1) · \(SceneTournage.duree(p.duree))", systemImage: "play.fill").font(.system(size: 13, weight: .bold)).monospacedDigit()
                                    .foregroundStyle(.black).padding(.horizontal, 12).frame(height: 36).background(Color.jaune, in: Capsule())
                            }
                            .accessibilityLabel("Revoir la prise \(n + 1)")
                        }
                        if let m = t.manquantes.first {
                            Button { t.aller(m) } label: {
                                Text(t.manquantes.count > 1 ? "Il manque \(t.manquantes.count) phrases" : "Il manque 1 phrase").font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white).padding(.horizontal, 12).frame(height: 36).background(Color.orange.opacity(0.9), in: Capsule())
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .defaultScrollAnchor(.center, for: .alignment)
            }
            if t.melange {
                HStack(spacing: 0) {
                    choix("Tout le script", !t.seulementMoi) { t.seulementMoi = false }
                    choix("Seulement face cam", t.seulementMoi) { t.seulementMoi = true }
                }
                .padding(3)
                .background(.black.opacity(0.5), in: Capsule())
            }
            Reglettes(camera: camera, couchee: couchee, qualiteFixe: couchee && !t.prises.isEmpty) { t.changerDeCamera() }
        }
    }

    private func choix(_ s: String, _ oui: Bool, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            Text(s).font(.system(size: 13, weight: .bold)).foregroundStyle(oui ? .black : .white)
                .padding(.horizontal, 14).frame(height: 34).background(oui ? Color.white : .clear, in: Capsule())
        }
    }

    private var croix: some View {
        Button { fermer() } label: { Image(systemName: "xmark").font(.headline.bold()).foregroundStyle(.white).frame(width: 42, height: 42).background(.black.opacity(0.4), in: Circle()) }
            .opacity(t.enregistre ? 0 : 1).disabled(t.enregistre || t.occupe).accessibilityLabel("Fermer")
    }

    private var lettres: some View {
        Button { texteOuvert = true } label: { Image(systemName: "textformat.size").font(.headline.bold()).foregroundStyle(.white).frame(width: 42, height: 42).background(.black.opacity(0.4), in: Circle()) }
            .opacity(t.enregistre ? 0 : 1).disabled(t.enregistre).accessibilityLabel("Régler le texte")
    }

    private var refaire: some View {
        Button { t.refaire() } label: { Label("Refaire", systemImage: "arrow.uturn.backward").font(.subheadline.bold()) }
            .opacity(t.prises.isEmpty || t.enregistre ? 0 : 1).disabled(t.prises.isEmpty || t.enregistre)
    }

    private var envoyer: some View {
        Button { Task { await t.envoyer() } } label: {
            Label("Envoyer", systemImage: "checkmark").font(.subheadline.bold()).lineLimit(1).fixedSize()
                .padding(.horizontal, 14).padding(.vertical, 10).background(Color.green, in: Capsule())
        }
        .opacity(t.prises.isEmpty || t.enregistre ? 0 : 1).disabled(t.prises.isEmpty || t.enregistre || t.occupe)
    }

    private func probleme(_ e: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 48)).foregroundStyle(.orange)
            Text(e).multilineTextAlignment(.center).foregroundStyle(.white).padding(.horizontal, 30)
            Button("Fermer") { fermer() }.font(.headline).foregroundStyle(Color.jaune)
        }
    }

    static func duree(_ s: Double) -> String { s < 60 ? "\(Int(s.rounded())) s" : String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

/// Après « Envoyer » : une seule chose à faire, la suivante.
private struct Depart: View {
    let sujet: Sujet
    let prises: Int
    /// Les phrases entendues dans ses prises : ce qu'il a déjà dit face caméra ne lui est pas redemandé au micro.
    let dites: Set<Int>
    let auMicro: (() -> Void)?
    let fermer: () -> Void
    @ObservedObject private var envois = Envois.shared

    private var resteAuMicro: Int { sujet.voixRecues > 0 ? 0 : sujet.phrases.indices.filter { !sujet.phrases[$0].camera && !dites.contains($0) }.count }
    private var arrive: Bool { !envois.contient(sujet.projet) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.93).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 60)).foregroundStyle(.green)
                Text(sujet.youtube ? "C'est dans la boîte 💪" : prises > 1 ? "\(prises) prises filmées 💪" : "Prise filmée 💪").font(.title2.bold())
                if let r = envois.refus {
                    Text(r).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                } else if arrive {
                    Label("Tout est arrivé chez Jarvis", systemImage: "checkmark").font(.headline).foregroundStyle(.green).accessibilityIdentifier("arrive")
                } else {
                    HStack(spacing: 10) { ProgressView().tint(.white); Text("Envoi : \(Int(envois.avance * 100)) %\(envois.reste(sujet.projet) > 1 ? ", encore \(envois.reste(sujet.projet))" : "")").monospacedDigit() }
                    Text("Garde l'appli ouverte. Si tu la fermes, ça reprendra là où ça en était.").font(.footnote).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                }
                if sujet.youtube {
                    Text("Elle se range toute seule dans sa vidéo.").foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
                } else if resteAuMicro > 0, let m = auMicro {
                    bouton("🎙️ Dire le reste au micro (\(resteAuMicro) phrase\(resteAuMicro > 1 ? "s" : ""))", .jaune) { m() }
                    Button("J'ai tout dit face caméra : lance le montage") { envois.monter(sujet.projet); fermer() }.font(.subheadline.bold()).foregroundStyle(.white.opacity(0.85)).padding(.top, 2)
                } else {
                    bouton("🎬 Lancer le montage", .jaune) { envois.monter(sujet.projet); fermer() }
                    if !arrive { Text("Zoé commence dès que tout est arrivé.").font(.footnote).foregroundStyle(.white.opacity(0.7)) }
                }
                Button("Fermer") { fermer() }.font(.headline).foregroundStyle(.white).padding(.top, 6)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 28)
            .frame(maxWidth: 460)
        }
        .onAppear { Rappel.permettre() }
    }

    private func bouton(_ s: String, _ c: Color, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Text(s).font(.headline).foregroundStyle(.black).multilineTextAlignment(.center).padding(.horizontal, 24).padding(.vertical, 14).background(c, in: Capsule()) }
    }
}

/// Revoir une prise avant de l'envoyer, et l'enlever si elle ne va pas.
private struct Revoir: View {
    let fichier: URL
    let supprimer: () -> Void
    @State private var lecteur: AVPlayer?
    @State private var sur = false

    var body: some View {
        VStack(spacing: 16) {
            if let l = lecteur { VideoPlayer(player: l).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)) }
            Button { sur = true } label: { Label("Supprimer cette prise", systemImage: "trash").font(.headline).foregroundStyle(.red) }
        }
        .padding(16)
        .background(Color.black)
        .onAppear {
            if !Oreillette.branchee { try? AVAudioSession.sharedInstance().overrideOutputAudioPort(.speaker) } // sinon le son sort tout bas, de l'écouteur
            let l = AVPlayer(url: fichier)
            lecteur = l
            l.play()
        }
        .onDisappear { lecteur?.pause(); try? AVAudioSession.sharedInstance().overrideOutputAudioPort(.none) }
        .confirmationDialog("Supprimer cette prise ?", isPresented: $sur, titleVisibility: .visible) { Button("Supprimer", role: .destructive) { supprimer() } }
    }
}

/// La taille du texte, et la façon dont il avance.
private struct ReglerTexte: View {
    @Binding var taille: Double
    let dictee: Bool
    @AppStorage("texteSuit") private var suit = true
    @AppStorage("texteVitesse") private var vitesse = 3.5

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Text("A").font(.system(size: 17, weight: .bold))
                Slider(value: $taille, in: 22...56, step: 2).tint(Color.jaune)
                Text("A").font(.system(size: 32, weight: .bold))
            }
            Toggle(isOn: $suit) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Le texte suit ma voix").font(.headline)
                    Text(dictee ? "Tu t'arrêtes, il s'arrête. Tu redis une phrase, il revient." : "Il avance quand tu parles, il s'arrête quand tu t'arrêtes.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .tint(Color.jaune)
            if !suit {
                HStack(spacing: 14) { Image(systemName: "tortoise.fill"); Slider(value: $vitesse, in: 1.5...6, step: 0.25).tint(Color.jaune); Image(systemName: "hare.fill") }
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .padding(.top, 8)
    }
}

/// Un écouteur est-il branché ? (AirPods ou fil)
enum Oreillette {
    static var branchee: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .headphones, .usbAudio].contains($0.portType) }
    }
}
