import AVFoundation
import Foundation

/// Une phrase de son texte.
struct Phrase: Hashable {
    enum Genre: String { case dite, action, libre }
    let texte: String
    var chapitre: String?
    var genre = Genre.dite
    /// Marquée « face caméra » dans le Studio (les autres se disent plutôt au micro).
    var camera = true
}

/// Le souffleur : quand il ne voit pas l'écran (caméra arrière), une voix lui dit chaque phrase à l'oreille, il la répète, et la
/// suivante arrive toute seule. Mêmes règles que le souffleur du PC. S'il hésite au milieu d'une phrase, on l'attend ;
/// s'il s'arrête en route, on la lui redit. Tout s'appelle depuis l'écran principal.
final class Souffleur: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Etat { case pret, dit, ecoute, attend, fini }

    @Published private(set) var i = 0
    @Published private(set) var etat = Etat.pret
    /// Toutes les phrases sont dites.
    var termine: (() -> Void)?
    private(set) var phrases: [Phrase] = []

    private let ecoute: Ecoute
    private let voix = AVSpeechSynthesizer()
    private var minuteur: Timer?
    private var apres: (() -> Void)?        // ce qui se passe quand la voix se tait
    private var enCours: AVSpeechUtterance?
    private var depuis = Date()
    private var fil = Fil([]), attendus = 0, entendus: [String] = []
    private var redites = 0, vides = 0
    private var chapitres: Set<String> = []

    init(ecoute: Ecoute) {
        self.ecoute = ecoute
        super.init()
        voix.delegate = self
    }

    // MARK: ce qu'il commande

    func poser(_ p: [Phrase]) { arreter(); phrases = p; i = 0; chapitres = []; etat = .pret }
    func aller(_ n: Int) { i = min(max(n, 0), max(phrases.count - 1, 0)) }

    /// Le film tourne : le temps de s'installer, puis il dit « go ».
    func partir() {
        guard !phrases.isEmpty else { return }
        etat = .pret
        if let c = phrases[i].chapitre { chapitres.insert(c) }
        attendre("C'est parti, ça filme. Installe-toi, et dis go quand tu es prêt.")
    }

    func arreter() {
        minuteur?.invalidate()
        minuteur = nil
        apres = nil
        // Seulement s'il parle : sinon chaque fin de prise attendait la réponse du service de la voix, l'écran figé avec elle.
        if enCours != nil, !Essai.actif { voix.stopSpeaking(at: .immediate) }
        enCours = nil
        ecoute.arreter()
        if etat != .fini { etat = .pret }
    }

    // MARK: le déroulé

    private func jouer() {
        guard i < phrases.count else { finir(); return }
        let p = phrases[i]
        if let c = p.chapitre, !chapitres.contains(c) {
            chapitres.insert(c)
            attendre("Chapitre terminé, souffle. Le prochain : \(c). Dis go quand tu es prêt.")
            return
        }
        let debut = p.genre == .action ? "À faire : " : p.genre == .libre ? "À toi, sans script : " : ""
        dire(debut + p.texte) { [weak self] in self?.ecouter(p) }
    }

    /// Il parle quand il veut : n'importe quel mot fait repartir. Une chaise qui bouge n'est pas un mot ; mais s'il insiste
    /// et que l'iPhone ne comprend pas, on repart quand même.
    private func attendre(_ t: String) {
        dire(t) { [weak self] in
            guard let self else { return }
            self.etat = .attend
            self.entendus = []
            self.ecoute.mots = { [weak self] m in self?.entendus = m }
            self.ecoute.commencer()
            self.chaque { [weak self] in
                guard let self else { return }
                let v = self.ecoute.voix, compris = !self.entendus.isEmpty || !self.ecoute.reconnait || Essai.actif
                if v.parle && v.silence > 0.5 && (compris || v.total > 1.5) { self.stop(); self.jouer() }
            }
        }
    }

    private func ecouter(_ p: Phrase) {
        etat = .ecoute
        let mots = Mots.simples(p.texte)
        fil = Fil(mots)
        attendus = mots.count
        entendus = []
        ecoute.mots = { [weak self] m in
            guard let self, !m.isEmpty else { return }
            self.entendus = m
            self.fil.entendre(m)
        }
        ecoute.commencer(aide: p.texte.split(separator: " ").map(String.init).filter { $0.count >= 5 })
        if Essai.actif { entendus = mots; fil.entendre(mots) }
        depuis = Date()
        chaque { [weak self] in self?.juger(p) }
    }

    /// Dix fois par seconde : a-t-il fini sa phrase ?
    private func juger(_ p: Phrase) {
        let v = ecoute.voix, passe = Date().timeIntervalSince(depuis)
        switch p.genre {
        case .libre:
            if v.parle && passe > 10 && v.silence > 5 { suivante() }
        case .action:
            if v.parle ? v.silence > 1.5 : passe > 8 { suivante() }
        case .dite:
            guard v.parle else {
                if passe > 15 { vides += 1; if vides >= 3 { vides = 0; stop(); attendre("Je t'attends. Dis go quand tu es prêt.") } else { stop(); jouer() } }
                return
            }
            vides = 0
            if entendus.count <= 2, entendus.contains(where: { ["repete", "redis", "pardon"].contains($0) }), v.silence > 0.5 { stop(); jouer(); return }
            guard ecoute.reconnait else { if v.silence > 1.3 { suivante() }; return }
            let finie = fil.ou >= attendus - 2 && entendus.count * 10 >= attendus * 6
            if finie && v.silence > 0.55 { suivante(); return }
            // Il s'est arrêté au milieu : il cherche ses mots, puis on la lui redit une fois. Après, on avance quand même.
            if v.silence > 2.4 { if redites == 0 { redites = 1; stop(); jouer() } else { suivante() } }
        }
    }

    private func suivante() {
        stop()
        redites = 0
        i += 1
        jouer()
    }

    private func finir() {
        etat = .fini
        i = max(phrases.count - 1, 0)
        dire("C'est fini, bravo. Je coupe la caméra.") { [weak self] in
            self?.etat = .fini
            self?.termine?()
        }
    }

    private func stop() { minuteur?.invalidate(); minuteur = nil; ecoute.arreter() }

    private func chaque(_ f: @escaping () -> Void) {
        minuteur?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { _ in f() }
        RunLoop.main.add(t, forMode: .common)
        minuteur = t
    }

    // MARK: sa voix

    /// La plus belle voix française installée sur l'iPhone. S'il n'en a téléchargé aucune, celle de l'iPhone : jamais une voix de robot
    /// (Eloquence, pour l'accessibilité), qu'Apple range au même niveau que les autres.
    private static let laVoix: AVSpeechSynthesisVoice? = {
        let belles = AVSpeechSynthesisVoice.speechVoices().filter { v in
            v.language.hasPrefix("fr") && v.quality != .default && !v.identifier.contains("eloquence")
        }
        func note(_ v: AVSpeechSynthesisVoice) -> Int {
            let deFrance = v.language == "fr-FR" ? 1 : 0
            return v.quality.rawValue * 2 + deFrance
        }
        return belles.max { note($0) < note($1) } ?? AVSpeechSynthesisVoice(language: "fr-FR")
    }()

    private func dire(_ t: String, puis: @escaping () -> Void) {
        if etat != .fini { etat = .dit }
        apres = puis
        let u = AVSpeechUtterance(string: t)
        u.voice = Souffleur.laVoix
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        enCours = u
        if Essai.actif { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.speechSynthesizer(AVSpeechSynthesizer(), didFinish: u) }; return }
        voix.speak(u)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        // L'écho de la voix ne compte pas comme la sienne.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.enCours === u, let f = self.apres else { return }
            self.enCours = nil
            self.apres = nil
            f()
        }
    }
}
