import AVFoundation
import Combine
import SwiftUI
import UIKit

/// Une prise filmée, gardée sur l'iPhone tant qu'il n'a pas touché « Envoyer ».
struct PriseFilmee: Codable, Identifiable, Equatable {
    let fichier: String
    var duree: Double
    /// La phrase où elle commence, et celles entendues dedans (par leur numéro dans tout le script).
    let de: Int
    let dites: [Int]
    /// Le sens dans lequel l'iPhone était posé (YouTube : les prises sont collées bout à bout).
    var angle: Double?
    var id: String { fichier }
}

/// Ce que le texte fait pendant qu'il parle (ses réglages, gardés d'une fois sur l'autre).
enum ReglagesTexte {
    static var suitLaVoix: Bool { UserDefaults.standard.object(forKey: "texteSuit") as? Bool ?? true }
    /// Mots par seconde quand il ne suit pas sa voix : 3,5, une parole normale devant une caméra.
    static var vitesse: Double { UserDefaults.standard.object(forKey: "texteVitesse") as? Double ?? 3.5 }
    static let rythme = 3.5
}

/// Un tournage dans l'appli, du premier mot à l'envoi : la caméra, le texte (ou le souffleur), et ses prises.
/// Chaque prise est écrite sur l'iPhone pendant qu'il filme : appli fermée ou téléphone éteint, elle est toujours là.
@MainActor
final class Tournage: ObservableObject {
    struct Parti: Equatable { let prises: Int; let dites: Set<Int> }
    let sujet: Sujet
    let camera: Camera
    let suivi = Suivi()
    let ecoute = Ecoute()
    let souffleur: Souffleur

    @Published private(set) var prises: [PriseFilmee] = []
    @Published private(set) var depuis: Date?          // le film tourne vraiment depuis cet instant
    @Published private(set) var occupe = false         // une prise s'ouvre ou se ferme
    @Published private(set) var parti: Parti?          // ses prises viennent de partir chez Jarvis
    @Published var erreur: String?
    /// « Seulement face cam » : seulement les lignes marquées face caméra dans le Studio.
    @Published var seulementMoi = false { didSet { if seulementMoi != oldValue { UserDefaults.standard.set(seulementMoi, forKey: "seulementMoi"); montrer() } } }

    private let dossier: URL
    private var aLEcran: [Int] = [], aLOreille: [Int] = []   // les phrases montrées, les phrases dictées
    private var debut = 0
    private var minuteur: Timer?
    private var dejaParle = 0.0, muet = 0.0, dernierMots: [String] = []
    private var abonne: AnyCancellable?

    init(_ s: Sujet) {
        sujet = s
        camera = Camera(ecouter: true, couchee: s.youtube)
        souffleur = Souffleur(ecoute: ecoute)
        dossier = Tournage.dossier(s.projet)
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        seulementMoi = melange && UserDefaults.standard.bool(forKey: "seulementMoi")
        retrouver()
        souffleur.termine = { [weak self] in self?.couper() }
        abonne = camera.$filme.removeDuplicates().dropFirst().sink { [weak self] f in
            DispatchQueue.main.async { if f { self?.partie() } }
        }
    }

    private static func dossier(_ projet: String) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("camera").appendingPathComponent(projet.replacingOccurrences(of: "/", with: "-"))
    }

    /// Combien de prises de cette vidéo sont filmées mais pas encore envoyées.
    static func gardees(_ projet: String) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: dossier(projet).path)) ?? []).filter { $0.hasSuffix(".mov") && Int($0.dropLast(4)) != nil }.count
    }

    /// Le script mélange des lignes face caméra et des lignes à dire au micro.
    var melange: Bool { sujet.phrases.contains { $0.camera } && sujet.phrases.contains { !$0.camera } }
    /// Il ne voit pas l'écran : c'est le souffleur qui lui dit son texte.
    var souffle: Bool { camera.reglages.arriere }
    var enregistre: Bool { depuis != nil }

    // MARK: ouvrir, fermer

    func ouvrir() async {
        Veille.tenir("tournage", true)
        montrer()
        aller(manquantes.first ?? prises.last.map { ($0.dites.max() ?? $0.de) + 1 } ?? 0)
        await camera.demarrer()
        await ecoute.preparer()
        camera.donnerLeSon(a: ecoute.recevoir)
        #if targetEnvironment(simulator)
        if Essai.actif { Task { await seul() } }
        #endif
    }

    func fermer() {
        minuteur?.invalidate()
        souffleur.arreter()
        ecoute.arreter()
        camera.donnerLeSon(a: nil)
        camera.eteindre()
        Veille.tenir("tournage", false)
        Task { await API.ping() }
    }

    // MARK: le texte

    private func montrer() {
        let ici = phrase
        let tout = sujet.phrases.indices.filter { !seulementMoi || sujet.phrases[$0].camera }
        aLEcran = tout.filter { sujet.phrases[$0].genre != .action }
        aLOreille = Array(tout)
        suivi.poser(aLEcran.map { sujet.phrases[$0].texte })
        souffleur.poser(aLOreille.map { sujet.phrases[$0] })
        aller(ici)
    }

    /// La phrase où il en est, par son numéro dans tout le script.
    var phrase: Int {
        let l = souffle ? aLOreille : aLEcran, k = souffle ? souffleur.i : suivi.phrase
        return l.indices.contains(k) ? l[k] : 0
    }

    func aller(_ n: Int) {
        suivi.aller(phrase: aLEcran.firstIndex { $0 >= n } ?? 0)
        souffleur.aller(aLOreille.firstIndex { $0 >= n } ?? 0)
    }

    func changerDeCamera() { let ici = phrase; camera.regler { $0.arriere.toggle() }; aller(ici) }

    /// Les phrases pas encore entendues dans ses prises. Vide quand l'appli ne peut pas le savoir : jamais une fausse alerte.
    var manquantes: [Int] {
        guard !sujet.youtube, !prises.isEmpty, prises.allSatisfy({ !$0.dites.isEmpty || $0.duree < 3 }) else { return [] }
        let dites = Set(prises.flatMap(\.dites)), camera = seulementMoi || sujet.voixRecues > 0
        return sujet.phrases.indices.filter { !dites.contains($0) && (!camera || sujet.phrases[$0].camera) }
    }

    // MARK: filmer

    /// Le gros bouton, ou le bouton de volume.
    func appuyer() {
        if enregistre {
            if let d = depuis, Date().timeIntervalSince(d) < 0.6 { return } // deux appuis trop vite : il filme, on ne coupe pas
            couper()
            return
        }
        guard camera.prete, !occupe else { return }
        erreur = nil
        guard camera.bienPose else { erreur = "Tourne l'iPhone à l'horizontale"; return }
        if sujet.youtube, let a = prises.first?.angle, a != Double(camera.angle) { erreur = "Remets l'iPhone dans le même sens que pour ta première prise"; return }
        guard Essai.actif || Place.libre > 700_000_000 else { erreur = "Il n'y a presque plus de place sur l'iPhone : libère un peu de place avant de filmer"; return }
        occupe = true
        debut = phrase
        let url = dossier.appendingPathComponent("\(Envois.maintenant).mov")
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        camera.filmer(vers: url) { [weak self] clip in self?.finie(url, clip) }
    }

    /// L'iPhone enregistre pour de vrai : le texte se met à suivre, ou le souffleur commence.
    private func partie() {
        depuis = Date()
        occupe = false
        if souffle { souffleur.partir(); return }
        suivi.commencer()
        dejaParle = 0; muet = 0; dernierMots = []
        ecoute.mots = { [weak self] m in self?.entendu(m) }
        ecoute.commencer(aide: suivi.aide)
        minuteur?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.avancer() } }
        RunLoop.main.add(t, forMode: .common)
        minuteur = t
    }

    private func entendu(_ m: [String]) {
        guard ReglagesTexte.suitLaVoix, m != dernierMots else { return }
        dernierMots = m
        muet = 0
        suivi.entendu(m)
    }

    /// Dix fois par seconde. Tant que la dictée entend ses mots, c'est elle qui fait avancer le texte. Sinon il avance à son rythme,
    /// seulement pendant qu'il parle : il s'arrête, le texte s'arrête.
    private func avancer() {
        guard ReglagesTexte.suitLaVoix else { suivi.avancer(0.1 * ReglagesTexte.vitesse); return }
        let total = ecoute.voix.total, parle = max(0, total - dejaParle)
        dejaParle = total
        muet += parle
        if !ecoute.reconnait || muet > 3 { suivi.avancer(parle * ReglagesTexte.rythme) }
    }

    func couper() {
        guard enregistre, !occupe else { return }
        occupe = true
        taire()
        camera.couper()
    }

    private func taire() {
        minuteur?.invalidate()
        minuteur = nil
        souffleur.arreter()
        ecoute.arreter()
    }

    private func finie(_ url: URL, _ clip: URL?) {
        let duree = depuis.map { Date().timeIntervalSince($0) } ?? 0
        taire() // un appel a pu couper le film avant lui
        depuis = nil
        occupe = false
        guard clip != nil else {
            erreur = "Cette prise n'a pas pu s'enregistrer, refais-la"
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard duree > 1.2 || Essai.actif else { try? FileManager.default.removeItem(at: url); return } // un appui par erreur
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var dites: [Int] = []
        if souffle {
            let ici = phrase, bouclee = souffleur.etat == .fini
            dites = aLOreille.filter { $0 >= debut && ($0 < ici || ($0 == ici && bouclee)) }
        } else {
            dites = suivi.dites.sorted().compactMap { aLEcran.indices.contains($0) ? aLEcran[$0] : nil }
        }
        prises.append(PriseFilmee(fichier: url.lastPathComponent, duree: duree, de: debut, dites: dites, angle: Double(camera.angle)))
        garder()
        // Tout est dit : la prochaine prise repart du début, ou de la première phrase qui manque.
        if souffle ? souffleur.etat == .fini : suivi.fini { aller(manquantes.first ?? 0) }
        camera.bilan { b in UserDefaults.standard.set(b, forKey: "bilan") }
    }

    /// Le texte repart du début de la dernière prise. Rien n'est effacé : Zoé garde la dernière bonne version de chaque phrase.
    func refaire() { if let p = prises.last { aller(p.de) } }

    func supprimer(_ p: PriseFilmee) {
        try? FileManager.default.removeItem(at: url(p))
        prises.removeAll { $0 == p }
        garder()
    }

    // MARK: ses prises, sur l'iPhone

    func url(_ p: PriseFilmee) -> URL { dossier.appendingPathComponent(p.fichier) }
    private var carnet: URL { dossier.appendingPathComponent("prises.json") }
    private func garder() { if let d = try? JSONEncoder().encode(prises) { try? d.write(to: carnet, options: .atomic) } }

    /// Ses prises d'avant, même celle qui tournait quand l'appli s'est fermée.
    private func retrouver() {
        let notees = (try? Data(contentsOf: carnet)).flatMap { try? JSONDecoder().decode([PriseFilmee].self, from: $0) } ?? []
        let tout = (try? FileManager.default.contentsOfDirectory(atPath: dossier.path)) ?? [], fichiers = tout.filter { $0.hasSuffix(".mov") && Int($0.dropLast(4)) != nil }
        // Un collage interrompu (appli fermée, plus de place) : ses prises sont toujours là, ce fichier à moitié fait ne sert à rien.
        for f in tout where f.hasPrefix("tout-") { try? FileManager.default.removeItem(at: dossier.appendingPathComponent(f)) }
        prises = notees.filter { fichiers.contains($0.fichier) }
        for f in fichiers where !notees.contains(where: { $0.fichier == f }) {
            let p = PriseFilmee(fichier: f, duree: 0, de: 0, dites: [])
            prises.append(p)
            Task {
                let d = (try? await AVURLAsset(url: url(p)).load(.duration).seconds) ?? 0
                if d > 1 { if let i = prises.firstIndex(of: p) { prises[i].duree = d; garder() } } else { supprimer(p) }
            }
        }
        prises.sort { $0.fichier < $1.fichier }
    }

    // MARK: l'envoi

    /// Ses prises partent vers SA vidéo. Une vidéo YouTube est un seul fichier : les prises sont collées bout à bout, sans rien recompresser.
    func envoyer() async {
        guard !prises.isEmpty, !occupe, !enregistre else { return }
        occupe = true
        defer { occupe = false }
        let bilan = Parti(prises: prises.count, dites: Set(prises.flatMap(\.dites)))
        do {
            if sujet.youtube {
                var f = url(prises[0])
                if prises.count > 1 {
                    f = dossier.appendingPathComponent("tout-\(Envois.maintenant).mov")
                    try await Film.coller(prises.map(url), vers: f)
                }
                try Envois.shared.confier(f, .long, sujet.projet, le: Envois.maintenant)
                for p in prises { try? FileManager.default.removeItem(at: url(p)) }
                prises = []
            } else {
                for p in prises {
                    try Envois.shared.confier(url(p), .cam, sujet.projet, le: Int(p.fichier.dropLast(4)) ?? Envois.maintenant)
                    prises.removeAll { $0 == p }
                }
            }
            garder()
            Envois.shared.partir()
            fermer()
            parti = bilan
        } catch { erreur = "Tes prises sont gardées, mais l'envoi n'a pas pu partir : \(error.localizedDescription)" }
    }

    #if targetEnvironment(simulator)
    /// La feuille que le faux iPhone ouvre (1 : le texte, 2 : revoir une prise).
    @Published private(set) var feuille = 0
    private var pire = 0.0, plusHaut = 9.0, avantCelle: Double?

    /// Pendant un glissement, la ligne passe un instant ailleurs : seul compte ce qui dure deux mots de suite.
    private func regarder() {
        guard let l = suivi.ligneALire else { return }
        if let a = avantCelle { pire = max(pire, min(a, l)); plusHaut = min(plusHaut, max(a, l)) }
        avantCelle = l
    }

    /// Le faux iPhone tourne tout seul : il lit, se trompe, redit une phrase, coupe, refait, envoie.
    private func seul() async {
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func filmer() async { appuyer(); await Essai.jusqua { enregistre } }
        func arreter() async { guard enregistre else { return }; let n = prises.count; couper(); await Essai.jusqua { prises.count > n } } // le souffleur a pu couper avant
        /// Ses prises partent, et on attend qu'elles soient chez Jarvis.
        func donner() async {
            await envoyer()
            await Essai.jusqua(120) { !Envois.shared.contient(sujet.projet) }
            await pause(4)
        }
        await Essai.jusqua { camera.prete }
        await pause(3)
        if Essai.demande("-avant") || Essai.demande("-arriere") { changerDeCamera(); await pause(2) }
        await filmer()
        if souffle { // le souffleur déroule tout seul : une longue prise, puis une courte (YouTube : les deux sont collées)
            await pause(24); await arreter(); await pause(2)
            await filmer(); await pause(9); await arreter(); await pause(2)
            await donner()
            await Essai.finie()
            return
        }
        await pause(1)
        let l = aLEcran.map { sujet.phrases[$0].texte }
        var dits: [String] = []
        for (n, p) in [l.first, l.dropFirst().first, l.dropFirst().first, l.dropFirst(2).first].compactMap({ $0 }).enumerated() {
            let mots = Mots.simples(p)
            for m in n == 1 ? mots.dropLast(2) : mots[...] { dits.append(m); suivi.entendu(dits); await pause(0.27); regarder() }
            await pause(0.5)
        }
        await arreter()
        await pause(3)
        if !sujet.youtube {
            feuille = 1; await pause(3); feuille = 0; await pause(1.5)
            let vues = Essai.vues
            feuille = 2; await Essai.jusqua { Essai.vues > vues }; await pause(1); feuille = 0; await pause(1.5)
        }
        refaire()
        await pause(1.5)
        let retour = suivi.ligneALire ?? 9 // « Refaire » : le texte est revenu tout en haut
        await filmer()
        await pause(1)
        dits = []
        for m in l.flatMap(Mots.simples) { dits.append(m); suivi.entendu(dits); await pause(0.2); regarder() }
        await pause(0.5)
        await arreter()
        await pause(3)
        await API.noter(["texte": sujet.projet, "bas": pire, "haut": plusHaut, "refaire": retour, "fin": suivi.ligneALire ?? 9])
        await donner()
        if !sujet.youtube {
            Envois.shared.monter(sujet.projet)
            await Essai.jusqua(120) { !Envois.shared.aMonter.contains(sujet.projet) }
            await pause(2)
        }
        await Essai.finie()
    }
    #endif
}

/// Coller des prises sans toucher à l'image ni au son.
enum Film {
    static func coller(_ morceaux: [URL], vers: URL) async throws {
        try? FileManager.default.removeItem(at: vers)
        let tout = AVMutableComposition()
        guard let image = tout.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let son = tout.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw ErreurJarvis(message: "les prises n'ont pas pu être collées") }
        var t = CMTime.zero
        for (n, f) in morceaux.enumerated() {
            let a = AVURLAsset(url: f)
            guard let v = try await a.loadTracks(withMediaType: .video).first else { continue }
            let s = try await a.loadTracks(withMediaType: .audio).first
            // L'image et le son s'arrêtent rarement au même instant : on coupe au plus court, pour ne laisser aucun trou entre deux prises.
            var fin = try await v.load(.timeRange).end
            if let s { fin = min(fin, try await s.load(.timeRange).end) }
            let entier = CMTimeRange(start: .zero, end: fin)
            try image.insertTimeRange(entier, of: v, at: t)
            if let s { try son.insertTimeRange(entier, of: s, at: t) }
            if n == 0 { image.preferredTransform = try await v.load(.preferredTransform) }
            t = t + entier.duration
        }
        guard let e = AVAssetExportSession(asset: tout, presetName: AVAssetExportPresetPassthrough) else { throw ErreurJarvis(message: "les prises n'ont pas pu être collées") }
        try await e.export(to: vers, as: .mov)
    }
}

/// La place qui reste sur l'iPhone.
enum Place {
    static var libre: Int64 {
        let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // L'iPhone répond parfois 0 à la première question : on prend alors la place brute, sans ce qu'il pourrait encore vider.
        let l = max(v?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v?.volumeAvailableCapacity ?? 0))
        return l > 0 ? l : .max
    }
    /// Combien de minutes il peut encore filmer avec ces réglages.
    static func minutes(_ r: ReglagesCamera) -> Int {
        let l = libre
        return l == .max ? 999 : Int(max(0, l - 700_000_000) / Int64(r.qualite.debit / 8) / 60)
    }
}
