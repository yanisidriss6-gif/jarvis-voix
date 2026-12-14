import AVFoundation
import Foundation

struct Prise: Codable, Identifiable, Equatable {
    let fichier: String
    let duree: Double
    let y0: Double
    var id: String { fichier }
}

private struct Sauvegarde: Codable {
    var prises: [Prise]
    var envoi: String
}

/// Enregistrement BRUT : session audio en mode par défaut (comme le Dictaphone, sans le traitement « appel » de Safari),
/// micro intégré, WAV 48 kHz 24 bits mono. Rien n'est filtré ni remonté ici.
/// Chaque prise est écrite tout de suite dans l'appli : fermeture ou plantage = rien de perdu.
@MainActor
final class Enregistreur: NSObject, ObservableObject {
    @Published private(set) var enCours = false
    @Published private(set) var prises: [Prise] = []
    @Published private(set) var niveaux: [Float] = Array(repeating: 0, count: 48)
    @Published private(set) var dureeEnCours: Double = 0
    @Published var erreur: String?

    let projet: String
    private(set) var envoi: String
    private let dossier: URL
    private var rec: AVAudioRecorder?
    private var lecteur: AVAudioPlayer?
    private var minuteur: Timer?
    private var y0Courant: Double = 0

    init(projet: String) {
        self.projet = projet
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dossier = docs.appendingPathComponent("prises").appendingPathComponent(projet.replacingOccurrences(of: "/", with: "-"))
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        envoi = Enregistreur.nouvelEnvoi()
        super.init()
        if let d = try? Data(contentsOf: fichierSauvegarde), let s = try? JSONDecoder().decode(Sauvegarde.self, from: d) {
            prises = s.prises.filter { FileManager.default.fileExists(atPath: dossier.appendingPathComponent($0.fichier).path) }
            envoi = s.envoi
        }
    }

    private static func nouvelEnvoi() -> String {
        "app\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(5).lowercased())"
    }

    private var fichierSauvegarde: URL { dossier.appendingPathComponent("prises.json") }
    func url(_ p: Prise) -> URL { dossier.appendingPathComponent(p.fichier) }
    var fichiers: [URL] { prises.map(url) }

    private func sauver() {
        if let d = try? JSONEncoder().encode(Sauvegarde(prises: prises, envoi: envoi)) { try? d.write(to: fichierSauvegarde) }
    }

    func preparer() async -> Bool {
        let ok: Bool = await withCheckedContinuation { c in
            AVAudioSession.sharedInstance().requestRecordPermission { c.resume(returning: $0) }
        }
        guard ok else { erreur = "Micro refusé : Réglages → Jarvis Voix → Micro"; return false }
        do {
            let s = AVAudioSession.sharedInstance()
            // .default = pas d'annulation d'écho ni de réduction de bruit (réservées à .voiceChat / .videoChat).
            // Pas de Bluetooth en entrée : le micro des AirPods (mode appel) est bien moins bon que celui de l'iPhone.
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try s.setPreferredSampleRate(48_000)
            if let integre = s.availableInputs?.first(where: { $0.portType == .builtInMic }) { try s.setPreferredInput(integre) }
            try s.setActive(true)
            return true
        } catch {
            erreur = "Micro indisponible : \(error.localizedDescription)"
            return false
        }
    }

    func demarrer(y0: Double) {
        guard !enCours else { return }
        lecteur?.stop()
        let nom = "prise-\(Int(Date().timeIntervalSince1970 * 1000)).wav"
        let reglages: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            let r = try AVAudioRecorder(url: dossier.appendingPathComponent(nom), settings: reglages)
            r.isMeteringEnabled = true
            guard r.record() else { erreur = "Le micro n'a pas démarré"; return }
            rec = r
            y0Courant = y0
            enCours = true
            dureeEnCours = 0
            minuteur = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.mesurer() }
            }
        } catch {
            erreur = "Le micro n'a pas démarré : \(error.localizedDescription)"
        }
    }

    private func mesurer() {
        guard let r = rec, enCours else { return }
        r.updateMeters()
        let db = r.averagePower(forChannel: 0)            // -160 … 0
        let v = max(0, min(1, (db + 55) / 55))
        niveaux.removeFirst()
        niveaux.append(v)
        dureeEnCours = r.currentTime
    }

    /// Lâcher le bouton = prise finie. Un appui trop court n'est pas une prise.
    func arreter() {
        guard let r = rec, enCours else { return }
        let duree = r.currentTime
        r.stop()
        minuteur?.invalidate(); minuteur = nil
        enCours = false
        rec = nil
        niveaux = Array(repeating: 0, count: niveaux.count)
        if duree < 0.6 { try? FileManager.default.removeItem(at: r.url); return }
        prises.append(Prise(fichier: r.url.lastPathComponent, duree: duree, y0: y0Courant))
        sauver()
    }

    /// Efface la dernière prise et renvoie l'endroit du texte où elle commençait.
    func refaireDerniere() -> Double? {
        guard let p = prises.popLast() else { return nil }
        try? FileManager.default.removeItem(at: url(p))
        sauver()
        return p.y0
    }

    func toutEffacer() {
        lecteur?.stop()
        for p in prises { try? FileManager.default.removeItem(at: url(p)) }
        prises = []
        envoi = Enregistreur.nouvelEnvoi()
        try? FileManager.default.removeItem(at: fichierSauvegarde)
    }

    func ecouter(_ p: Prise) {
        lecteur?.stop()
        lecteur = try? AVAudioPlayer(contentsOf: url(p))
        lecteur?.play()
    }

    func liberer() {
        if enCours { arreter() }
        lecteur?.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
