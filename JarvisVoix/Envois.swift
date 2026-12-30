import Foundation
import UIKit
import UserNotifications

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
    /// Rien ne part pour l'instant (Tailscale éteint, pas de réseau) : dit à l'écran, au lieu d'une roue qui tourne sans fin.
    @Published private(set) var panne: String?
    /// Ce qui est déjà arrivé du colis en route, de 0 à 1.
    @Published private(set) var avance = 0.0
    /// Il a touché « Lance le montage » : dès que tout est arrivé, Jarvis s'y met.
    @Published private(set) var aMonter: [String]
    /// Un montage vient d'être lancé (l'écran d'accueil se met à jour).
    @Published private(set) var lances = 0

    private var enRoute = false
    private var garde: String?              // le dernier hook : il peut encore le refaire
    private var refuses: Set<String> = []   // par leur nom : l'iPhone écrit le même chemin de deux façons
    private var fond = UIBackgroundTaskIdentifier.invalid
    private let dossier: URL

    private init() {
        dossier = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("depart")
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        aMonter = UserDefaults.standard.stringArray(forKey: "aMonter") ?? []
        compter()
    }

    nonisolated static var maintenant: Int { Int(Date().timeIntervalSince1970 * 1000) }

    private func compter() {
        colis = ((try? FileManager.default.contentsOfDirectory(at: dossier, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { Colis($0) }.sorted { $0.le < $1.le }
        if colis.isEmpty { avance = 0; panne = nil }
        Veille.tenir("envois", aPartir > 0)
    }

    /// Ce qui doit encore partir. Un fichier refusé par Jarvis attend son choix : il ne tient pas l'écran allumé et ne le relance pas.
    var aPartir: Int { colis.count - nRefuses }

    func contient(_ projet: String) -> Bool { colis.contains { $0.projet == projet } }
    /// Combien de fichiers de cette vidéo sont encore en route.
    func reste(_ projet: String) -> Int { colis.filter { $0.projet == projet }.count }

    func effacer(_ f: URL) {
        try? FileManager.default.removeItem(at: f)
        if garde == f.lastPathComponent { garde = nil }
        compter()
    }

    /// Une prise finie rejoint la file (déplacée d'un coup, jamais copiée). Un film en cours n'y entre jamais : il partirait à moitié.
    @discardableResult
    func confier(_ f: URL, _ g: Genre, _ projet: String, le: Int) throws -> URL {
        let vers = dossier.appendingPathComponent("\(le)~\(g.rawValue)~\(projet).mov")
        try? FileManager.default.removeItem(at: vers)
        try FileManager.default.moveItem(at: f, to: vers)
        compter()
        return vers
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
        garde = dernier?.lastPathComponent
        lancer()
    }

    private func lancer() {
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
            if let c = colis.first(where: { $0.url.lastPathComponent != garde && !refuses.contains($0.url.lastPathComponent) }) {
                avance = 0
                do {
                    try await API.envoyer(c) { x in Task { @MainActor in self.avance = x } }
                    try? FileManager.default.removeItem(at: c.url)
                    rates = 0
                    refus = nil
                    panne = nil
                } catch let e as RefusJarvis {
                    // Jarvis a répondu non (vidéo déjà partie, en train d'être montée) : on le dit, on réessaie à la prochaine ouverture.
                    refuses.insert(c.url.lastPathComponent)
                    refus = e.message
                } catch {
                    if rates > 0 { panne = API.dire(error) + " Rien n'est perdu, tout repartira tout seul." } // une seule coupure ne se dit pas
                    await souffler()
                }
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
            } else {
                if colis.isEmpty { Rappel.enlever() }
                return
            }
        }
    }

    /// Le dernier hook reste gardé : il peut encore le refaire.
    func reessayer() { refuses = []; refus = nil; lancer() }

    /// Combien de fichiers Jarvis a refusés (vidéo déjà partie…).
    var nRefuses: Int { colis.filter { refuses.contains($0.url.lastPathComponent) }.count }
    /// Il n'en veut plus : c'est lui qui le dit, jamais l'appli.
    func jeterLesRefuses() {
        for c in colis where refuses.contains(c.url.lastPathComponent) { try? FileManager.default.removeItem(at: c.url) }
        refuses = []
        refus = nil
        compter()
    }
}

/// Il quitte l'appli avant la fin d'un envoi : un rappel trois minutes après, pour que rien ne reste dans l'iPhone sans qu'il le sache.
enum Rappel {
    /// Demandé une seule fois, à la fin d'un tournage, jamais pendant.
    static func permettre() { if !Essai.actif { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } } }

    static func poser(_ n: Int) {
        let c = UNMutableNotificationContent()
        c.title = n > 1 ? "\(n) vidéos attendent dans ton iPhone" : "Une vidéo attend dans ton iPhone"
        c.body = n > 1 ? "Ouvre Jarvis Voix une minute, elles partent toutes seules." : "Ouvre Jarvis Voix une minute, elle part toute seule."
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "envois", content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 180, repeats: false)))
    }

    static func enlever() {
        let c = UNUserNotificationCenter.current()
        c.removePendingNotificationRequests(withIdentifiers: ["envois"])
        c.removeDeliveredNotifications(withIdentifiers: ["envois"])
    }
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
