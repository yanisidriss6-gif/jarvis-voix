import Foundation
import UIKit

/// Tout ce qui part chez Jarvis : ses hooks, ses prises face caméra, ses vidéos YouTube. Chaque fichier attend dans l'appli, part
/// par morceaux, l'un après l'autre, et reprend au même endroit (réseau coupé, appli fermée). Il n'est effacé de l'iPhone
/// qu'une fois rangé dans sa vidéo : rien ne se perd.
@MainActor
final class Envois: ObservableObject {
    enum Genre: String { case hook, cam, long }

    /// Le nom du fichier dit tout : l'heure du tournage, ce que c'est, et la vidéo.
    struct Colis: Equatable {
        let url: URL, le: Int, genre: Genre, projet: String

        init?(_ f: URL) {
            let p = f.deletingPathExtension().lastPathComponent.split(separator: "~", maxSplits: 2)
            guard f.pathExtension == "mov", p.count == 3, let le = Int(p[0]), let g = Genre(rawValue: String(p[1])) else { return nil }
            url = f; self.le = le; genre = g; projet = String(p[2])
        }
    }

    static let shared = Envois()
    @Published private(set) var colis: [Colis] = []
    @Published private(set) var refus: String?
    /// Ce qui est déjà arrivé du colis en route, de 0 à 1.
    @Published private(set) var avance = 0.0
    /// Il a touché « Lance le montage » : dès que tout est arrivé, Jarvis s'y met.
    @Published private(set) var aMonter: [String]
    /// Un montage vient d'être lancé (l'écran d'accueil se met à jour).
    @Published private(set) var lances = 0

    private var enRoute = false
    private var garde: URL?                 // le dernier hook : il peut encore le refaire
    private var refuses: Set<URL> = []
    private var fond = UIBackgroundTaskIdentifier.invalid
    private let dossier: URL

    private init() {
        dossier = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("depart")
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        aMonter = UserDefaults.standard.stringArray(forKey: "aMonter") ?? []
        compter()
    }

    func neuf(_ g: Genre, _ projet: String, le: Int = Envois.maintenant) -> URL { dossier.appendingPathComponent("\(le)~\(g.rawValue)~\(projet).mov") }
    nonisolated static var maintenant: Int { Int(Date().timeIntervalSince1970 * 1000) }

    private func compter() {
        colis = ((try? FileManager.default.contentsOfDirectory(at: dossier, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { Colis($0) }.sorted { $0.le < $1.le }
        if colis.isEmpty { avance = 0 }
        Veille.tenir("envois", !colis.isEmpty)
    }

    func contient(_ projet: String) -> Bool { colis.contains { $0.projet == projet } }
    /// Combien de fichiers de cette vidéo sont encore en route.
    func reste(_ projet: String) -> Int { colis.filter { $0.projet == projet }.count }

    func effacer(_ f: URL) {
        try? FileManager.default.removeItem(at: f)
        if garde == f { garde = nil }
        compter()
    }

    /// Une prise finie rejoint la file (déplacée d'un coup, jamais copiée).
    func confier(_ f: URL, _ g: Genre, _ projet: String, le: Int) throws {
        let vers = neuf(g, projet, le: le)
        try? FileManager.default.removeItem(at: vers)
        try FileManager.default.moveItem(at: f, to: vers)
        compter()
    }

    func monter(_ projet: String) {
        if !aMonter.contains(projet) { aMonter.append(projet) }
        UserDefaults.standard.set(aMonter, forKey: "aMonter")
        partir()
    }

    private func oublierMontage(_ projet: String) {
        aMonter.removeAll { $0 == projet }
        UserDefaults.standard.set(aMonter, forKey: "aMonter")
    }

    /// Envoie tout, sauf le dernier hook tant qu'il peut le refaire.
    func partir(sauf dernier: URL? = nil) {
        garde = dernier
        compter()
        guard !enRoute, Config.shared.relie else { return }
        enRoute = true
        // Laisse finir s'il quitte l'appli juste après. Quand l'iPhone dit stop, on s'arrête : la suite repart à la prochaine ouverture.
        fond = UIApplication.shared.beginBackgroundTask(withName: "envois") { [weak self] in self?.rendreFond() }
        Task {
            await boucle()
            enRoute = false
            rendreFond()
        }
    }

    private func rendreFond() {
        guard fond != .invalid else { return }
        UIApplication.shared.endBackgroundTask(fond)
        fond = .invalid
    }

    private func boucle() async {
        var rates = 0, essais: [String: Int] = [:]
        // Réseau coupé : on insiste, de plus en plus doucement, tant que l'appli est ouverte.
        func souffler() async {
            rates = min(rates + 1, 10)
            try? await Task.sleep(nanoseconds: UInt64(rates) * 1_500_000_000)
        }
        while true {
            compter()
            if let c = colis.first(where: { $0.url != garde && !refuses.contains($0.url) }) {
                avance = 0
                do {
                    try await API.envoyer(c) { x in Task { @MainActor in self.avance = x } }
                    try? FileManager.default.removeItem(at: c.url)
                    rates = 0
                    refus = nil
                } catch let e as RefusJarvis {
                    // Jarvis a répondu non (vidéo déjà partie, en train d'être montée) : on le dit, on réessaie à la prochaine ouverture.
                    refuses.insert(c.url)
                    refus = e.message
                } catch { await souffler() }
            } else if let p = aMonter.first(where: { !contient($0) }) {
                // Toutes ses prises sont arrivées : le montage peut partir.
                do {
                    try await API.lancer(p)
                    oublierMontage(p)
                    lances += 1
                    rates = 0
                } catch let e as RefusJarvis {
                    essais[p, default: 0] += 1
                    if e.plusTard, essais[p]! < 4 { try? await Task.sleep(nanoseconds: 30_000_000_000) } else { oublierMontage(p); refus = e.message }
                } catch { await souffler() }
            } else { return }
        }
    }

    func reessayer() { refuses = []; refus = nil; partir() }
}

/// L'écran reste allumé tant que quelqu'un en a besoin (il filme, une vidéo part).
@MainActor
enum Veille {
    private static var raisons: Set<String> = []
    static func tenir(_ r: String, _ oui: Bool) {
        if oui { raisons.insert(r) } else { raisons.remove(r) }
        UIApplication.shared.isIdleTimerDisabled = !raisons.isEmpty
    }
}
