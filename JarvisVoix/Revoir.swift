import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// Une vidéo en grand, lue tout de suite, le son sur le haut-parleur : une prise, son dernier clip, ou la vidéo finie qui attend son hook.
struct Lecteur: View {
    let url: URL
    @State private var lecteur: AVPlayer?

    var body: some View {
        ZStack {
            Color(white: 0.08)
            if let l = lecteur { VideoPlayer(player: l) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear {
            if !Oreillette.branchee { try? AVAudioSession.sharedInstance().overrideOutputAudioPort(.speaker) } // sinon le son sort tout bas, de l'écouteur
            let l = AVPlayer(url: url)
            lecteur = l
            l.play()
        }
        .onDisappear { lecteur?.pause(); try? AVAudioSession.sharedInstance().overrideOutputAudioPort(.none) }
        #if targetEnvironment(simulator)
        // Le faux iPhone dit s'il a vraiment vu des images avancer.
        .task {
            guard Essai.actif else { return }
            await Essai.jusqua(40) { (lecteur?.currentTime().seconds ?? 0) > 1.4 }
            let s = lecteur?.currentTime().seconds ?? -1
            let vu: Double = s.isFinite ? s : -1, de: String = url.isFileURL ? "iPhone" : "Jarvis"
            await API.noter(["video": vu, "de": de])
            Essai.vues += 1
        }
        #endif
    }
}

/// Une prise filmée : il la regarde, il peut l'enlever.
struct Revoir: View {
    let fichier: URL
    let supprimer: () -> Void
    @State private var sur = false

    var body: some View {
        VStack(spacing: 16) {
            Lecteur(url: fichier)
            Button { sur = true } label: { Label("Supprimer cette prise", systemImage: "trash").font(.headline).foregroundStyle(.red) }
        }
        .padding(16)
        .background(Color.black)
        .confirmationDialog("Supprimer cette prise ?", isPresented: $sur, titleVisibility: .visible) { Button("Supprimer", role: .destructive) { supprimer() } }
    }
}

/// Son dernier hook : il le garde, ou il le refait.
struct RevoirClip: View {
    let clip: URL
    let refaire: () -> Void
    @Environment(\.dismiss) private var fermer

    var body: some View {
        VStack(spacing: 14) {
            Lecteur(url: clip)
            HStack(spacing: 10) {
                BoutonBas("Refaire", "arrow.uturn.backward") { refaire(); fermer() }
                BoutonBas("Il est bon", "checkmark", plein: true) { fermer() }
            }
        }
        .padding(16)
        .background(Color.black)
    }
}

/// La vidéo finie, sans son hook : dire sa phrase la fait partir, alors il peut la regarder avant.
struct VoirVideo: View {
    let hook: Hook
    let passer: () -> Void
    @Environment(\.dismiss) private var fermer
    @State private var url: URL?
    @State private var erreur: String?

    var body: some View {
        VStack(spacing: 14) {
            Text(hook.titre).font(.headline).multilineTextAlignment(.center).foregroundStyle(.white).lineLimit(2)
            if let u = url { Lecteur(url: u) } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(white: 0.08))
                    if let e = erreur { Text(e).font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.white).padding(30) } else { ProgressView().tint(.white).scaleEffect(1.3) }
                }
            }
            HStack(spacing: 10) {
                BoutonBas("Pas celle-ci", "forward.end") { passer(); fermer() }
                BoutonBas("Filmer mon hook", "video.fill", plein: true) { fermer() }
            }
        }
        .padding(16)
        .background(Color.black)
        .task { do { url = try await API.video(hook.projet) } catch { erreur = API.dire(error) } }
    }
}

private struct BoutonBas: View {
    let texte: String, image: String, plein: Bool, action: () -> Void
    init(_ t: String, _ i: String, plein: Bool = false, action: @escaping () -> Void) { texte = t; image = i; self.plein = plein; self.action = action }

    var body: some View {
        Button(action: action) {
            Label(texte, systemImage: image).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(plein ? .black : .white)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(plein ? Color.jaune : Color(white: 0.2), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// La petite image de son dernier clip, comme dans l'appareil photo : il la touche, il le revoit.
struct Vignette: View {
    let clip: URL
    let action: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: action) {
            ZStack {
                Color(white: 0.2)
                if let i = image { Image(uiImage: i).resizable().scaledToFill() }
                Image(systemName: "play.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 3)
            }
            .frame(width: 38, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(.white.opacity(0.75), lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Revoir mon clip")
        .task(id: clip) {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: clip))
            g.appliesPreferredTrackTransform = true
            g.maximumSize = CGSize(width: 240, height: 420)
            if let i = try? await g.image(at: CMTime(seconds: 0.6, preferredTimescale: 600)).image { image = UIImage(cgImage: i) }
        }
    }
}
