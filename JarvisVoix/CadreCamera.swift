import SwiftUI

extension Color {
    /// Le jaune de Yanis.
    static let jaune = Color(red: 1, green: 0.769, blue: 0)
}

/// Ce que voit la caméra, avec les gestes de l'appareil photo : un appui = netteté et lumière à cet endroit, le doigt qui monte ou
/// descend juste après = plus clair ou plus sombre, un appui long = tout est bloqué, deux doigts = zoom.
struct CadreCamera: View {
    @ObservedObject var camera: Camera
    @State private var vise: CGPoint?
    @State private var quand = Date.distantPast
    @State private var zoomDe: CGFloat?
    @State private var lumiereDe: Float?

    var body: some View {
        ZStack {
            if Essai.actif { FauxDecor(couchee: camera.couchee) } else {
                ApercuCamera(camera: camera) { dans, ici, long in
                    vise = ici
                    quand = Date()
                    if camera.bloquee || !long { camera.viser(dans) }
                    if long { camera.bloquer(true); UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
                }
            }
            if !camera.prete { Color.black.opacity(0.55).allowsHitTesting(false) }
            if let p = vise { Viseur(lumiere: camera.lumiere, bloque: camera.bloquee).position(p).allowsHitTesting(false) }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { d in
                    guard vise != nil else { return }
                    let de = lumiereDe ?? camera.lumiere
                    lumiereDe = de
                    quand = Date()
                    camera.eclairer(de - Float(d.translation.height / 140))
                }
                .onEnded { _ in lumiereDe = nil }
        )
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { g in
                    let de = zoomDe ?? camera.zoom
                    zoomDe = de
                    camera.zoomer(de * g.magnification)
                }
                .onEnded { _ in zoomDe = nil }
        )
        .task(id: quand) {
            guard vise != nil else { return }
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { vise = nil }
        }
    }
}

/// Le petit carré jaune et son soleil.
private struct Viseur: View {
    let lumiere: Float
    let bloque: Bool

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3).stroke(Color.jaune, lineWidth: 1.5).frame(width: 74, height: 74)
            ZStack {
                Capsule().fill(Color.jaune.opacity(0.7)).frame(width: 1.5, height: 100)
                Image(systemName: bloque ? "lock.fill" : "sun.max.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(Color.jaune)
                    .padding(3).background(Color.black.opacity(0.35), in: Circle())
                    .offset(y: CGFloat(-lumiere) * 22)
            }
            .frame(width: 24)
        }
        .padding(.leading, 32) // le carré reste centré sous le doigt
        .shadow(color: .black.opacity(0.5), radius: 2)
    }
}

/// Une petite pastille à toucher, comme dans l'appareil photo.
struct Puce: View {
    let texte: String
    var allumee = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(texte)
                .font(.system(size: 13, weight: .bold)).monospacedDigit().lineLimit(1).fixedSize()
                .foregroundStyle(allumee ? Color.jaune : .white)
                .padding(.horizontal, 12).frame(minWidth: 38, minHeight: 38)
                .background(.black.opacity(0.5), in: Capsule())
        }
    }
}

/// Les réglages de l'appareil photo, sous la main : qualité, flou, objectif, caméra avant ou arrière. Jamais pendant qu'il filme.
struct Reglettes: View {
    @ObservedObject var camera: Camera
    /// L'iPhone est couché : tout tient sur une ligne.
    var couchee = false
    /// Une vidéo YouTube en plusieurs prises garde la même caméra et la même qualité du début à la fin.
    var qualiteFixe = false
    /// Changer de caméra change aussi ce qui lui donne son texte (écran ou souffleur).
    var retourner: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            if camera.bloquee {
                Button { camera.bloquer(false) } label: {
                    Label("Netteté et lumière bloquées", systemImage: "lock.fill").font(.footnote.bold()).foregroundStyle(.black)
                        .padding(.horizontal, 12).padding(.vertical, 6).background(Color.jaune, in: Capsule())
                }
            }
            if camera.reglages.portrait {
                if camera.tropSombre {
                    Label("Trop sombre pour le flou : ajoute de la lumière", systemImage: "lightbulb.fill").font(.footnote.bold()).foregroundStyle(Color.jaune)
                        .padding(.horizontal, 12).padding(.vertical, 6).background(.black.opacity(0.5), in: Capsule())
                }
                HStack(spacing: 10) {
                    Text("Flou").font(.footnote.bold())
                    // À droite = plus de flou (un petit « ƒ »).
                    Slider(value: Binding(get: { force }, set: { x in camera.regler { $0.ouverture = ouverture(x) } }), in: 0...1).tint(Color.jaune).frame(width: 170)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 4).background(.black.opacity(0.5), in: Capsule())
            }
            if !couchee, camera.zooms.count > 1 { HStack(spacing: 8) { objectifs } }
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Puce(texte: camera.reglages.nom) { camera.regler { $0.changerQualite() } }
                        .accessibilityLabel("Qualité \(camera.reglages.nom)")
                    if camera.portraitPossible {
                        Puce(texte: "ƒ Flou", allumee: camera.reglages.portrait) { camera.regler { $0.portrait.toggle() } }
                    }
                }
                .disabled(qualiteFixe).opacity(qualiteFixe ? 0.45 : 1)
                if couchee, camera.zooms.count > 1 { objectifs }
                Button { if let r = retourner { r() } else { camera.regler { $0.arriere.toggle() } } } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 46, height: 38).background(.black.opacity(0.5), in: Capsule())
                }
                .disabled(qualiteFixe).opacity(qualiteFixe ? 0.45 : 1)
                .accessibilityLabel(camera.reglages.arriere ? "Passer à la caméra avant" : "Passer à la caméra arrière")
            }
        }
        .disabled(!camera.prete)
    }

    @ViewBuilder private var objectifs: some View {
        ForEach(camera.zooms, id: \.self) { z in
            Puce(texte: Reglettes.fois(actif(z) ? camera.zoom : z), allumee: actif(z)) { camera.zoomer(z) }
        }
    }

    /// L'objectif en cours : le plus proche en dessous du zoom.
    private func actif(_ z: CGFloat) -> Bool { z == (camera.zooms.last { $0 <= camera.zoom + 0.02 } ?? camera.zooms.first) }
    static func fois(_ z: CGFloat) -> String { String(format: z.rounded() == z ? "%.0f×" : "%.1f×", Double(z)).replacingOccurrences(of: ".", with: ",") }

    // Le flou va de « aucun presque » (grand ƒ) à « beaucoup » (petit ƒ), au même rythme pour l'œil d'un bout à l'autre.
    private var force: Double {
        let b = camera.ouvertures, f = camera.reglages.ouverture > 0 ? camera.reglages.ouverture : min(max(4.5, b.lowerBound), b.upperBound)
        return Double(log(b.upperBound / f) / log(b.upperBound / b.lowerBound))
    }
    private func ouverture(_ x: Double) -> Float {
        let b = camera.ouvertures
        return min(max(b.upperBound * pow(b.lowerBound / b.upperBound, Float(x)), b.lowerBound), b.upperBound)
    }
}

/// Le bouton rouge.
struct BoutonFilmer: View {
    let filme: Bool
    let pret: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.9), lineWidth: 4).frame(width: 82, height: 82)
                RoundedRectangle(cornerRadius: filme ? 8 : 33, style: .continuous)
                    .fill(Color.red)
                    .frame(width: filme ? 34 : 66, height: filme ? 34 : 66)
            }
            .animation(.spring(response: 0.25), value: filme)
        }
        .disabled(!pret)
        .opacity(pret ? 1 : 0.4)
        .accessibilityLabel(filme ? "Couper" : "Filmer")
    }
}

/// Quelque chose l'empêche de filmer : une phrase, sous son texte.
struct Alerte: View {
    let texte: String
    init(_ t: String) { texte = t }

    var body: some View {
        Text(texte).font(.subheadline.bold()).multilineTextAlignment(.center).foregroundStyle(.black)
            .padding(.horizontal, 14).padding(.vertical, 8).background(Color.orange, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Entre son appui et le vrai départ du film : s'il parle déjà, son premier mot est mangé.
struct Patience: View {
    var body: some View {
        Text("Attends…").font(.subheadline.bold()).foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 5).background(.black.opacity(0.5), in: Capsule())
    }
}

/// « ● 12,4 s » : le film tourne.
struct Chrono: View {
    let depuis: Date

    var body: some View {
        TimelineView(.periodic(from: depuis, by: 0.1)) { t in
            let s = max(0, t.date.timeIntervalSince(depuis))
            Text(s < 60 ? "● " + String(format: "%.1f s", s).replacingOccurrences(of: ".", with: ",") : String(format: "● %d:%02d", Int(s) / 60, Int(s) % 60))
                .font(.subheadline.bold()).monospacedDigit().foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Color.red, in: Capsule())
        }
    }
}

/// Sur le faux iPhone : une pièce claire et une silhouette, pour voir si le texte se lit et ce qu'il cache.
private struct FauxDecor: View {
    let couchee: Bool

    var body: some View {
        GeometryReader { g in
            let h = g.size.height, w = g.size.width, tete = couchee ? h * 0.42 : w * 0.46
            ZStack {
                LinearGradient(colors: [Color(white: 0.88), Color(red: 0.62, green: 0.55, blue: 0.47)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Ellipse().fill(Color(red: 0.3, green: 0.34, blue: 0.42)).frame(width: tete * 2.1, height: tete * 2.4).position(x: w * (couchee ? 0.62 : 0.5), y: h * (couchee ? 1.18 : 0.98))
                Ellipse().fill(Color(red: 0.8, green: 0.62, blue: 0.5)).frame(width: tete, height: tete * 1.28).position(x: w * (couchee ? 0.62 : 0.5), y: h * (couchee ? 0.45 : 0.52))
            }
        }
        .clipped()
    }
}
