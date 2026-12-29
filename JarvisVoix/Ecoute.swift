import AVFoundation
import QuartzCore
import Speech

/// L'oreille de l'appli : elle entend ce qu'il dit pendant qu'il filme, seulement pour faire avancer son texte ou le souffleur.
/// Tout se passe dans l'iPhone : rien n'est gardé, rien n'est envoyé. Le film, lui, ne passe jamais par ici.
final class Ecoute {
    /// Les mots reconnus depuis `commencer`, sur l'écran principal. Le dernier peut encore changer.
    var mots: (([String]) -> Void)?
    /// La dictée en français est installée et permise : le texte peut suivre ses mots. Sinon il avance quand il parle.
    private(set) var reconnait = false

    private let reco = SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))
    private let verrou = NSLock()
    private var demande: SFSpeechAudioBufferRecognitionRequest?
    private var tache: SFSpeechRecognitionTask?
    private var numero = 0
    private var aide: [String] = []
    private var debut = 0.0, rates = 0
    private var convertisseur: AVAudioConverter?
    private let net = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    // Parle-t-il ? Mesuré sur le volume, comme le souffleur du PC.
    private var fond = -50.0, monte = 0.0, creux = 0.0, dernier = 0.0, parle = false, total = 0.0

    func preparer() async {
        if Essai.actif { reconnait = true; return }
        let permis: Bool = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        reconnait = permis && (reco?.supportsOnDeviceRecognition ?? false)
        // Un premier tour à vide : la dictée est déjà chargée quand il appuie sur le bouton.
        if reconnait { await MainActor.run { commencer() } }
    }

    /// Repart de zéro. `aide` : les mots de son texte, pour que l'iPhone reconnaisse les noms propres.
    func commencer(aide a: [String] = []) {
        arreter()
        aide = a
        rates = 0
        remettre()
        debut = CACurrentMediaTime()
        if !Essai.actif { ouvrir() }
    }

    func arreter() {
        verrou.lock()
        numero += 1
        let d = demande
        demande = nil
        verrou.unlock()
        d?.endAudio()
        tache?.cancel()
        tache = nil
    }

    private func ouvrir() {
        guard reconnait, let reco, reco.isAvailable else { return }
        let d = SFSpeechAudioBufferRecognitionRequest()
        d.shouldReportPartialResults = true
        d.requiresOnDeviceRecognition = true
        d.taskHint = .dictation
        d.addsPunctuation = false
        d.contextualStrings = aide
        verrou.lock()
        numero += 1
        let n = numero
        demande = d
        verrou.unlock()
        debut = CACurrentMediaTime()
        tache = reco.recognitionTask(with: d) { [weak self] r, e in
            guard let self, self.numero == n else { return }
            if let r { self.mots?(Mots.simples(r.bestTranscription.formattedString)) }
            if e != nil || r?.isFinal == true { self.reprendre(n) }
        }
    }

    /// L'iPhone arrête d'écouter après un long silence, ou se trompe : on rouvre l'oreille. Trois ratés d'affilée = elle n'est pas là.
    private func reprendre(_ n: Int) {
        rates = CACurrentMediaTime() - debut < 1 ? rates + 1 : 0
        if rates >= 3 { reconnait = false; arreter(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.numero == n else { return }
            self.arreter()
            self.ouvrir()
        }
    }

    // MARK: le volume

    /// Depuis `remettre` : a-t-il parlé, depuis combien de temps se tait-il, et combien de secondes a-t-il parlé ?
    struct Voix { let parle: Bool; let silence: Double; let total: Double }

    var voix: Voix {
        if Essai.actif { // le faux iPhone n'a pas de micro : il « parle » une seconde, puis se tait
            let t = CACurrentMediaTime() - debut
            return Voix(parle: t > 0.5, silence: max(0, t - 1.5), total: min(max(0, t - 0.5), 1))
        }
        verrou.lock(); defer { verrou.unlock() }
        return Voix(parle: parle, silence: parle ? CACurrentMediaTime() - dernier : 0, total: total)
    }

    func remettre() {
        verrou.lock(); defer { verrou.unlock() }
        parle = false; monte = 0; creux = 0; dernier = 0; total = 0
    }

    // MARK: le son du micro, bout par bout

    func recevoir(_ b: CMSampleBuffer) {
        guard let p = reduire(b), let x = p.floatChannelData?[0] else { return }
        let n = Int(p.frameLength), duree = Double(n) / net.sampleRate
        var somme = 0.0
        for i in 0..<n { somme += Double(x[i] * x[i]) }
        let db = 10 * log10(somme / Double(n) + 1e-12), maintenant = CACurrentMediaTime()
        verrou.lock()
        // Le bruit de la pièce : il descend vite, il remonte très doucement, et jamais pendant qu'il parle.
        if db < fond { fond += (db - fond) * 0.1 } else if monte == 0 { fond += (db - fond) * 0.004 }
        if db > max(fond + 12, -58) {
            monte += duree
            creux = 0
            if monte > 0.2 { parle = true; dernier = maintenant }
        } else {
            creux += duree
            if creux > 0.25 { monte = 0 } // un petit creux entre deux syllabes n'est pas un silence
        }
        if monte > 0.2 { total += duree }
        let d = demande
        verrou.unlock()
        d?.append(p)
    }

    /// Le son du film, réduit à ce que la dictée attend : une voie, 16 000 mesures par seconde.
    private func reduire(_ b: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let d = b.formatDescription, b.numSamples > 0 else { return nil }
        let f = AVAudioFormat(cmAudioFormatDescription: d)
        guard let brut = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(b.numSamples)) else { return nil }
        brut.frameLength = brut.frameCapacity
        do { try b.copyPCMData(fromRange: 0..<b.numSamples, into: brut.mutableAudioBufferList) } catch { return nil }
        if convertisseur == nil || convertisseur!.inputFormat != f { convertisseur = AVAudioConverter(from: f, to: net) }
        let place = AVAudioFrameCount(Double(b.numSamples) * net.sampleRate / f.sampleRate) + 64
        guard let c = convertisseur, let sortie = AVAudioPCMBuffer(pcmFormat: net, frameCapacity: place) else { return nil }
        var donne = false
        c.convert(to: sortie, error: nil) { _, etat in
            if donne { etat.pointee = .noDataNow; return nil }
            donne = true
            etat.pointee = .haveData
            return brut
        }
        return sortie.frameLength > 0 ? sortie : nil
    }
}
