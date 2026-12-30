import AVFoundation
import SwiftUI
import UIKit

/// Ce qu'il choisit, gardé d'une fois sur l'autre. De base : les réglages de son appareil photo (1080p, 60 images par seconde).
struct ReglagesCamera: Codable, Equatable {
    enum Qualite: String, Codable, CaseIterable {
        case hd60, uhd30, uhd60

        var large: Int32 { self == .hd60 ? 1920 : 3840 }
        var haut: Int32 { self == .hd60 ? 1080 : 2160 }
        var images: Int32 { self == .uhd30 ? 30 : 60 }
        var nom: String {
            switch self {
            case .hd60: return "1080p · 60"
            case .uhd30: return "4K · 30"
            case .uhd60: return "4K · 60"
            }
        }
        /// Débit de l'image : toujours au-dessus de l'appareil photo de l'iPhone (23 Mb/s en 1080p 60).
        var debit: Int {
            switch self {
            case .hd60: return 36_000_000
            case .uhd30: return 60_000_000
            case .uhd60: return 90_000_000
            }
        }
        var suivante: Qualite { Qualite.allCases[(Qualite.allCases.firstIndex(of: self)! + 1) % Qualite.allCases.count] }
    }

    var qualite = Qualite.hd60
    /// Le flou derrière lui. Apple ne le fait qu'à 30 images par seconde, dans son appareil photo aussi.
    var portrait = false
    /// Force du flou (0 = celle d'Apple). Petit chiffre = plus de flou.
    var ouverture: Float = 0
    var arriere = false

    /// Debout (hooks, facecams), il se filme : on ouvre toujours la caméra avant. Couché (YouTube), l'arrière, la plus belle.
    static func lire(couchee: Bool) -> ReglagesCamera {
        let garde = UserDefaults.standard.data(forKey: cle(couchee)).flatMap { try? JSONDecoder().decode(ReglagesCamera.self, from: $0) }
        var r = garde ?? ReglagesCamera(arriere: couchee)
        if !couchee { r.arriere = false }
        return r
    }
    func garder(couchee: Bool) { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: ReglagesCamera.cle(couchee)) } }
    private static func cle(_ couchee: Bool) -> String { couchee ? "cameraCouchee" : "camera" }

    /// Ce qui sera vraiment filmé, écrit comme dans l'appareil photo.
    var nom: String { portrait ? (qualite == .hd60 ? "1080p · 30" : "4K · 30") : qualite.nom }
    /// Un appui sur la qualité : la suivante (avec le flou, seule la taille change).
    mutating func changerQualite() { qualite = portrait ? (qualite == .hd60 ? .uhd30 : .hd60) : qualite.suivante }
}

/// La caméra de l'iPhone, sans filtre ni effet : même capteur et même format que son appareil photo, image pas retournée,
/// couleurs normales (pas de HDR), son de l'iPhone tel quel, en stéréo.
final class Camera: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let film = AVCaptureMovieFileOutput()
    private let images = AVCaptureVideoDataOutput()
    private let sons = AVCaptureAudioDataOutput()
    /// Tout ce qui règle la caméra passe par ici, jamais par l'écran.
    private let file = DispatchQueue(label: "fr.yanis.jarvisvoix.camera")
    /// Les images et le son en direct, l'un après l'autre.
    private let direct = DispatchQueue(label: "fr.yanis.jarvisvoix.direct", qos: .userInteractive)
    private var entree: AVCaptureDeviceInput?
    private var micro: AVCaptureDeviceInput?
    private var ecrivain: Ecrivain?
    private var ecoute: ((CMSampleBuffer) -> Void)?
    private var fini: ((URL?) -> Void)?
    private var ouvert: URL?
    private var lumiereVue: NSKeyValueObservation?
    private var avis: [NSObjectProtocol] = []
    /// L'image à l'écran : elle dit si le téléphone est vraiment à l'horizontale (YouTube).
    weak var calque: AVCaptureVideoPreviewLayer?
    private var niveau: AVCaptureDevice.RotationCoordinator?
    private var niveauVu: NSKeyValueObservation?
    /// Le son sert aussi à faire avancer son texte (ou le souffleur) : pas pour ses hooks, une seule phrase.
    private let ecouter: Bool
    let couchee: Bool

    @Published private(set) var prete = false
    @Published private(set) var filme = false
    @Published private(set) var reglages: ReglagesCamera
    /// Les objectifs à portée de doigt : 0,5× 1× 2× 5×.
    @Published private(set) var zooms: [CGFloat] = [1]
    /// Ce que l'écran affiche à côté du zoom : « 1× », « 0,5× »…
    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var lumiere: Float = 0
    @Published private(set) var bloquee = false
    @Published private(set) var portraitPossible = false
    @Published private(set) var ouvertures: ClosedRange<Float> = 2...16
    @Published private(set) var tropSombre = false
    @Published var erreur: String?
    /// Le dernier film a été coupé par l'iPhone (un appel, une autre appli, plus de place), pas par lui : sa phrase n'est pas entière.
    private(set) var interrompue = false
    private var voulu = false

    init(ecouter: Bool = false, couchee: Bool = false) {
        self.ecouter = ecouter
        self.couchee = couchee
        var r = ReglagesCamera.lire(couchee: couchee)
        // Ses hooks : toujours 1080p 60 et net à l'ouverture. Un doigt sur une pastille ne change pas toutes ses séries suivantes.
        if !ecouter, !couchee { r.qualite = .hd60; r.portrait = false }
        reglages = r
        super.init()
    }

    // MARK: ouvrir, fermer

    func demarrer() async {
        if Essai.actif { await MainActor.run { prete = true; portraitPossible = true; zooms = reglages.arriere ? [0.5, 1, 2, 5] : [1] }; return }
        let image = await AVCaptureDevice.requestAccess(for: .video)
        let son = await AVCaptureDevice.requestAccess(for: .audio)
        guard image, son else {
            await MainActor.run { erreur = "Caméra ou micro refusés : Réglages → Jarvis Voix" }
            return
        }
        await MainActor.run { ecouterLeSysteme() }
        let r = reglages
        file.async { [weak self] in
            guard let self else { return }
            do {
                try self.monter(r)
                if !self.session.isRunning { self.session.startRunning() }
                DispatchQueue.main.async { self.prete = true }
            } catch {
                DispatchQueue.main.async { self.erreur = "Caméra indisponible : \(error.localizedDescription)" }
            }
        }
    }

    func eteindre() {
        for a in avis { NotificationCenter.default.removeObserver(a) }
        avis = []
        file.async { [weak self] in
            guard let self else { return }
            self.arreterLeFilm()
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    /// Un appel, une autre appli qui prend la caméra : on attend, et elle revient toute seule après.
    private func ecouterLeSysteme() {
        guard avis.isEmpty else { return }
        let c = NotificationCenter.default
        avis = [
            c.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.prete = false
                if self.filme, !self.voulu { self.interrompue = true }
                self.file.async { self.arreterLeFilm() } // ce qui est filmé est gardé
            },
            c.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in self?.prete = true },
            c.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.file.async { if !self.session.isRunning { self.session.startRunning() } }
            },
            c.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.reprendre() },
        ]
    }

    /// De retour devant l'appli. L'iPhone n'annonce pas toujours la fin d'une interruption : sans ça, le bouton rouge pouvait rester gris.
    private func reprendre() {
        guard !filme else { return }
        file.async { [weak self] in
            guard let self, self.entree != nil, self.ouvert == nil, !self.film.isRecording else { return }
            if !self.session.isRunning { self.session.startRunning() }
            let ok = self.session.isRunning && !self.session.isInterrupted
            DispatchQueue.main.async { self.prete = ok }
        }
    }

    // MARK: ses réglages

    /// Un réglage changé : gardé, puis appliqué tout de suite. Jamais pendant qu'il filme.
    func regler(_ change: (inout ReglagesCamera) -> Void) {
        guard !filme else { return }
        var r = reglages
        change(&r)
        guard r != reglages else { return }
        let refaire = r.qualite != reglages.qualite || r.portrait != reglages.portrait || r.arriere != reglages.arriere
        reglages = r
        r.garder(couchee: couchee)
        if Essai.actif { zooms = r.arriere ? [0.5, 1, 2, 5] : [1]; return }
        if refaire { prete = false }
        file.async { [weak self] in
            guard let self else { return }
            guard refaire else { self.flou(r); return }
            do {
                try self.monter(r)
                DispatchQueue.main.async { self.prete = true }
            } catch {
                // Ce réglage n'existe pas sur cet iPhone : on revient au réglage de base, il peut toujours filmer.
                let base = ReglagesCamera(arriere: r.arriere)
                try? self.monter(base)
                DispatchQueue.main.async { self.reglages = base; base.garder(couchee: self.couchee); self.prete = true }
            }
        }
    }

    private func monter(_ r: ReglagesCamera) throws {
        session.beginConfiguration()
        do { try preparer(r) } catch { session.commitConfiguration(); throw error }
        session.commitConfiguration()
        // Certains réglages ne sont acceptés qu'une fois la caméra en place : le flou demandé est vraiment là.
        if r.portrait, #available(iOS 26.0, *), let e = entree, !e.isCinematicVideoCaptureEnabled, e.isCinematicVideoCaptureSupported {
            session.beginConfiguration()
            e.isCinematicVideoCaptureEnabled = true
            session.commitConfiguration()
            flou(r)
        }
        encoder(r)
        if couchee, let c = entree?.device { DispatchQueue.main.async { self.suivreLeNiveau(c) } }
    }

    private func objectif(_ r: ReglagesCamera) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType]
        if r.portrait { types = r.arriere ? [.builtInDualWideCamera] : [.builtInTrueDepthCamera] }
        else { types = r.arriere ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera] : [.builtInWideAngleCamera] }
        for t in types { if let c = AVCaptureDevice.default(t, for: .video, position: r.arriere ? .back : .front) { return c } }
        return nil
    }

    private func preparer(_ r: ReglagesCamera) throws {
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        guard let c = objectif(r) else { throw ErreurJarvis(message: "caméra introuvable") }
        if entree?.device.uniqueID != c.uniqueID {
            if let e = entree { session.removeInput(e); entree = nil }
            let e = try AVCaptureDeviceInput(device: c)
            guard session.canAddInput(e) else { throw ErreurJarvis(message: "elle est déjà prise par une autre appli") }
            session.addInput(e)
            entree = e
        }
        // Tant que le flou est allumé, Apple interdit de toucher à la netteté : on l'éteint d'abord.
        if !r.portrait, #available(iOS 26.0, *), let e = entree, e.isCinematicVideoCaptureEnabled { e.isCinematicVideoCaptureEnabled = false }
        let souffle = ecouter && r.arriere
        preparerLeSon(souffle: souffle)
        if micro == nil, let m = AVCaptureDevice.default(for: .audio), let s = try? AVCaptureDeviceInput(device: m), session.canAddInput(s) {
            session.addInput(s)
            micro = s
        }
        guard micro != nil else { throw ErreurJarvis(message: "le micro est pris par une autre appli (un appel ?)") } // jamais un film muet sans le dire
        // En stéréo, comme l'appareil photo. Avec le souffleur, le micro arrière seul, tourné vers lui. Aucun nettoyage du son.
        if let s = micro, s.isMultichannelAudioModeSupported(.stereo) { s.multichannelAudioMode = souffle ? .none : .stereo }

        // Avec le flou, l'enregistreur d'Apple garde l'image nette et le flou à part : le montage ne verrait pas le flou.
        // On écrit donc le film nous-mêmes, image par image. Sans flou, c'est l'enregistreur d'Apple.
        if r.portrait {
            retirer(film)
            images.alwaysDiscardsLateVideoFrames = false
            images.setSampleBufferDelegate(self, queue: direct)
            try ajouter(images)
        } else {
            retirer(images)
            film.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600) // l'appli se ferme en plein film : au pire 2 s perdues
            try ajouter(film)
        }
        // Le son en direct fait avancer son texte. Avant iOS 26, il ne pouvait pas s'écouter en même temps que l'enregistreur d'Apple.
        if r.portrait { ecouterLeSon() } else if ecouter, #available(iOS 26.0, *) { ecouterLeSon() } else { retirer(sons) }

        guard let f = Camera.format(c, r) else { throw ErreurJarvis(message: "ce réglage n'existe pas sur cet iPhone") }
        try c.lockForConfiguration()
        c.activeFormat = f
        if f.supportedColorSpaces.contains(.sRGB) { c.activeColorSpace = .sRGB }
        let cadence = CMTime(value: 1, timescale: r.portrait ? 30 : r.qualite.images)
        c.activeVideoMinFrameDuration = cadence
        c.activeVideoMaxFrameDuration = cadence
        if !r.portrait, c.isFocusModeSupported(.continuousAutoFocus) { c.focusMode = .continuousAutoFocus }
        if !r.portrait, c.isSmoothAutoFocusSupported { c.isSmoothAutoFocusEnabled = true } // la netteté glisse, elle ne saute pas
        if c.isExposureModeSupported(.continuousAutoExposure) { c.exposureMode = .continuousAutoExposure }
        if c.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { c.whiteBalanceMode = .continuousAutoWhiteBalance }
        let p = Camera.plage(c, flou: r.portrait)
        let un: CGFloat = 1 / c.displayVideoZoomFactorMultiplier // « 1× », comme à l'ouverture de l'appareil photo
        c.videoZoomFactor = min(max(un, p.lowerBound), p.upperBound)
        c.unlockForConfiguration()

        if r.portrait, #available(iOS 26.0, *), let e = entree, e.isCinematicVideoCaptureSupported { e.isCinematicVideoCaptureEnabled = true }
        flou(r)
        // L'enregistreur d'Apple note « à tourner de 90° » dans le fichier, comme l'appareil photo. Image par image, c'est l'Ecrivain qui le note.
        if let v = film.connection(with: .video) { orienter(v, couchee ? 0 : 90) }
        if let v = images.connection(with: .video) { orienter(v, 0) }
        surveillerLaLumiere(c, r)

        let possible = Camera.flouPossible(arriere: r.arriere), bornes = Camera.bornesDuFlou(f), objectifs = Camera.objectifs(c, r)
        DispatchQueue.main.async {
            self.portraitPossible = possible
            if let b = bornes { self.ouvertures = b }
            self.zooms = objectifs
            self.zoom = 1
            self.lumiere = 0
            self.bloquee = false
        }
    }

    /// Le souffleur parle dans son AirPod pendant que l'iPhone enregistre avec SON micro (jamais celui de l'AirPod, bien moins bon).
    /// Sinon, l'iPhone règle le son tout seul, comme pour son appareil photo.
    private func preparerLeSon(souffle: Bool) {
        session.automaticallyConfiguresApplicationAudioSession = !souffle
        guard souffle else { return }
        let a = AVAudioSession.sharedInstance()
        try? a.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetoothA2DP, .defaultToSpeaker])
        try? a.setActive(true)
        guard let m = a.availableInputs?.first(where: { $0.portType == .builtInMic }) else { return }
        try? a.setPreferredInput(m)
        // Le micro du dos de l'iPhone, qui écoute surtout devant lui : c'est là que Yanis parle.
        if let d = m.dataSources?.first(where: { $0.orientation == .back }) {
            if d.supportedPolarPatterns?.contains(.cardioid) == true { try? d.setPreferredPolarPattern(.cardioid) }
            try? m.setPreferredDataSource(d)
        }
    }

    /// Jusqu'où il peut zoomer. Avec le flou, Apple réduit cette plage : en sortir pourrait fermer l'appli.
    private static func plage(_ c: AVCaptureDevice, flou: Bool) -> ClosedRange<CGFloat> {
        let quinze: CGFloat = 15 / c.displayVideoZoomFactorMultiplier
        var de: CGFloat = c.minAvailableVideoZoomFactor
        var a: CGFloat = min(c.maxAvailableVideoZoomFactor, quinze)
        if flou, #available(iOS 26.0, *) {
            de = max(de, c.activeFormat.videoMinZoomFactorForCinematicVideo)
            a = min(a, c.activeFormat.videoMaxZoomFactorForCinematicVideo)
        }
        a = max(de, a)
        return de...a
    }

    /// 0,5× 1× 2× 5× : les vrais objectifs de l'iPhone, plus le 2× du grand capteur.
    private static func objectifs(_ c: AVCaptureDevice, _ r: ReglagesCamera) -> [CGFloat] {
        guard r.arriere, !r.portrait else { return [1] }
        let unite = c.displayVideoZoomFactorMultiplier, maxi = c.maxAvailableVideoZoomFactor * unite
        let vrais = [c.minAvailableVideoZoomFactor * unite, 1, 2] + c.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) * unite }
        return Array(Set(vrais.map { ($0 * 10).rounded() / 10 })).filter { $0 <= maxi }.sorted()
    }

    /// YouTube : l'image suit la façon dont le téléphone est posé.
    private func suivreLeNiveau(_ c: AVCaptureDevice) {
        let n = AVCaptureDevice.RotationCoordinator(device: c, previewLayer: calque)
        niveau = n
        niveauVu = n.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.redresser() }
        }
    }

    /// L'image à l'écran, droite.
    func redresser() {
        guard couchee, let a = niveau?.videoRotationAngleForHorizonLevelPreview, let v = calque?.connection,
              v.videoRotationAngle != a, v.isVideoRotationAngleSupported(a) else { return }
        v.videoRotationAngle = a
    }

    /// De combien tourner le film pour qu'il soit droit. Debout, toujours pareil ; couché, selon la façon dont l'iPhone est posé.
    var angle: CGFloat { couchee ? niveau?.videoRotationAngleForHorizonLevelCapture ?? 0 : 90 }
    /// Le téléphone est-il posé comme il faut ? Debout, toujours oui.
    var bienPose: Bool { !couchee || Essai.actif || angle == 0 || angle == 180 }

    private func ajouter(_ o: AVCaptureOutput) throws {
        if session.outputs.contains(o) { return }
        guard session.canAddOutput(o) else { throw ErreurJarvis(message: "enregistrement impossible") }
        session.addOutput(o)
    }

    private func retirer(_ o: AVCaptureOutput) { if session.outputs.contains(o) { session.removeOutput(o) } }

    private func ecouterLeSon() {
        sons.setSampleBufferDelegate(self, queue: direct)
        if !session.outputs.contains(sons), session.canAddOutput(sons) { session.addOutput(sons) }
    }

    /// Le format le plus proche de son appareil photo : la bonne taille et la bonne cadence, des couleurs « vidéo » normales
    /// (sinon le montage les lirait de travers), des pixels jamais regroupés (plus net), et le champ le plus large.
    private static func format(_ c: AVCaptureDevice, _ r: ReglagesCamera) -> AVCaptureDevice.Format? {
        let q = r.qualite, images = Double(r.portrait ? 30 : q.images)
        let bons = c.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let t = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            guard d.width == q.large, d.height == q.haut,
                  t == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || t == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return false }
            if r.portrait { return flouPossible(f) }
            return f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= images && $0.maxFrameRate >= images - 0.1 }
        }
        func note(_ f: AVCaptureDevice.Format) -> (Int, Int, Float, Double) {
            let normales = CMFormatDescriptionGetMediaSubType(f.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            return (normales ? 0 : 1, f.isVideoBinned ? 1 : 0, -f.videoFieldOfView, f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
        }
        return bons.min { note($0) < note($1) }
    }

    private static func flouPossible(_ f: AVCaptureDevice.Format) -> Bool {
        if #available(iOS 26.0, *) { return f.isCinematicVideoCaptureSupported }
        return false
    }

    private static func flouPossible(arriere: Bool) -> Bool {
        guard let c = AVCaptureDevice.default(arriere ? .builtInDualWideCamera : .builtInTrueDepthCamera, for: .video, position: arriere ? .back : .front) else { return false }
        return c.formats.contains { flouPossible($0) }
    }

    private static func bornesDuFlou(_ f: AVCaptureDevice.Format) -> ClosedRange<Float>? {
        if #available(iOS 26.0, *), f.minSimulatedAperture > 0, f.maxSimulatedAperture > f.minSimulatedAperture { return f.minSimulatedAperture...f.maxSimulatedAperture }
        return nil
    }

    private func flou(_ r: ReglagesCamera) {
        guard r.portrait, #available(iOS 26.0, *), let e = entree, e.isCinematicVideoCaptureEnabled else { return }
        let f = e.device.activeFormat
        guard f.minSimulatedAperture > 0 else { return }
        e.simulatedAperture = r.ouverture > 0 ? min(max(r.ouverture, f.minSimulatedAperture), f.maxSimulatedAperture) : f.defaultSimulatedAperture
    }

    private func surveillerLaLumiere(_ c: AVCaptureDevice, _ r: ReglagesCamera) {
        lumiereVue = nil
        DispatchQueue.main.async { self.tropSombre = false }
        guard r.portrait, #available(iOS 26.0, *) else { return }
        lumiereVue = c.observe(\.cinematicVideoCaptureSceneMonitoringStatuses, options: [.initial, .new]) { [weak self] c, _ in
            let sombre = c.cinematicVideoCaptureSceneMonitoringStatuses.contains(.notEnoughLight)
            DispatchQueue.main.async { self?.tropSombre = sombre }
        }
    }

    private func orienter(_ v: AVCaptureConnection, _ angle: CGFloat) {
        if v.isVideoStabilizationSupported { v.preferredVideoStabilizationMode = .auto }
        if v.isVideoRotationAngleSupported(angle) { v.videoRotationAngle = angle }
        if v.isVideoMirroringSupported {
            v.automaticallyAdjustsVideoMirroring = false
            v.isVideoMirrored = false
        }
    }

    /// H.264 comme son appareil photo (le montage le lit partout), HEVC seulement quand l'iPhone n'a que lui (4K 60).
    private func encoder(_ r: ReglagesCamera) {
        guard !r.portrait, let v = film.connection(with: .video) else { return }
        let codecs = film.availableVideoCodecTypes
        guard let codec = [AVVideoCodecType.h264, .hevc].first(where: { codecs.contains($0) }) else { return }
        var o: [String: Any] = [AVVideoCodecKey: codec]
        if film.supportedOutputSettingsKeys(for: v).contains(AVVideoCompressionPropertiesKey) {
            o[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: r.qualite.debit]
        }
        film.setOutputSettings(o, for: v)
    }

    // MARK: les gestes de l'appareil photo

    private func surLaCamera(_ f: @escaping (AVCaptureDevice) -> Void) {
        file.async { [weak self] in
            guard let c = self?.entree?.device, (try? c.lockForConfiguration()) != nil else { return }
            f(c)
            c.unlockForConfiguration()
        }
    }

    /// Un appui sur l'image : netteté et lumière faites à cet endroit. `p` va de 0 à 1 dans le repère de la caméra.
    func viser(_ p: CGPoint) {
        let flou = reglages.portrait
        bloquee = false
        lumiere = 0
        surLaCamera { c in
            if !flou, c.isFocusPointOfInterestSupported, c.isFocusModeSupported(.continuousAutoFocus) { c.focusPointOfInterest = p; c.focusMode = .continuousAutoFocus }
            if c.isExposurePointOfInterestSupported, c.isExposureModeSupported(.continuousAutoExposure) { c.exposurePointOfInterest = p; c.exposureMode = .continuousAutoExposure }
            if c.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { c.whiteBalanceMode = .continuousAutoWhiteBalance }
            c.setExposureTargetBias(0, completionHandler: nil)
        }
    }

    /// Un appui long : netteté, lumière et couleurs ne bougent plus (« Verrouillage AE/AF »).
    func bloquer(_ oui: Bool) {
        let flou = reglages.portrait
        bloquee = oui
        surLaCamera { c in
            if !flou { let m: AVCaptureDevice.FocusMode = oui ? .locked : .continuousAutoFocus; if c.isFocusModeSupported(m) { c.focusMode = m } }
            let e: AVCaptureDevice.ExposureMode = oui ? .locked : .continuousAutoExposure
            if c.isExposureModeSupported(e) { c.exposureMode = e }
            let b: AVCaptureDevice.WhiteBalanceMode = oui ? .locked : .continuousAutoWhiteBalance
            if c.isWhiteBalanceModeSupported(b) { c.whiteBalanceMode = b }
        }
    }

    /// Le petit soleil : plus clair ou plus sombre, de -2 à +2.
    func eclairer(_ x: Float) {
        lumiere = min(2, max(-2, x))
        let v = lumiere, rebloquer = bloquee
        surLaCamera { c in
            if rebloquer, c.isExposureModeSupported(.continuousAutoExposure) { c.exposureMode = .continuousAutoExposure }
            c.setExposureTargetBias(min(max(v, c.minExposureTargetBias), c.maxExposureTargetBias), completionHandler: nil)
        }
        guard rebloquer else { return }
        file.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let c = self?.entree?.device, (try? c.lockForConfiguration()) != nil else { return }
            if c.isExposureModeSupported(.locked) { c.exposureMode = .locked }
            c.unlockForConfiguration()
        }
    }

    func zoomer(_ x: CGFloat) {
        if Essai.actif { zoom = min(max(x, 1), 5); return }
        let flou = reglages.portrait
        file.async { [weak self] in
            guard let self, let c = self.entree?.device, (try? c.lockForConfiguration()) != nil else { return }
            let unite = c.displayVideoZoomFactorMultiplier, p = Camera.plage(c, flou: flou)
            let voulu: CGFloat = x / unite
            let v: CGFloat = min(max(voulu, p.lowerBound), p.upperBound)
            c.videoZoomFactor = v
            c.unlockForConfiguration()
            DispatchQueue.main.async { self.zoom = v * unite }
        }
    }

    /// Donne le son en direct à celui qui fait avancer le texte. Le film n'y touche pas.
    func donnerLeSon(a f: ((CMSampleBuffer) -> Void)?) { direct.async { [weak self] in self?.ecoute = f } }

    // MARK: filmer

    func filmer(vers url: URL, fini: @escaping (URL?) -> Void) {
        interrompue = false
        voulu = false
        #if targetEnvironment(simulator)
        if Essai.actif { filme = true; self.fini = fini; Essai.clip = url; try? Data(count: 4_000_000).write(to: url); return }
        #endif
        let debit = reglages.qualite.debit, angle = self.angle
        file.async { [weak self] in
            guard let self, self.session.isRunning, !self.film.isRecording, self.ouvert == nil else {
                DispatchQueue.main.async { fini(nil) }
                return
            }
            try? FileManager.default.removeItem(at: url)
            self.fini = fini
            self.ouvert = url
            if self.session.outputs.contains(self.film) {
                guard let v = self.film.connection(with: .video), v.isActive else { self.rendre(nil); return }
                if v.videoRotationAngle != angle, v.isVideoRotationAngleSupported(angle) { v.videoRotationAngle = angle }
                self.film.startRecording(to: url, recordingDelegate: self)
                return
            }
            do {
                let e = try Ecrivain(url, images: self.images, sons: self.sons, debit: debit, angle: angle)
                self.direct.async { self.ecrivain = e }
                DispatchQueue.main.async { self.filme = true }
            } catch { self.rendre(nil) }
        }
    }

    #if targetEnvironment(simulator)
    /// Sur le faux iPhone : comme si un appel coupait la phrase.
    func interrompre() { interrompue = true; couper() }
    #endif

    func couper() {
        voulu = true
        #if targetEnvironment(simulator)
        if Essai.actif {
            guard let u = Essai.clip else { return }
            Essai.clip = nil
            file.async { [weak self] in Essai.film(vers: u, couche: self?.couchee ?? false); self?.rendre(u) }
            return
        }
        #endif
        file.async { [weak self] in self?.arreterLeFilm() }
    }

    private func arreterLeFilm() {
        if film.isRecording { film.stopRecording(); return }
        guard let url = ouvert else { return }
        direct.async { [weak self] in
            guard let self, let e = self.ecrivain else { return }
            self.ecrivain = nil
            e.finir { bon in self.file.async { self.rendre(bon ? url : nil) } }
        }
    }

    private func rendre(_ url: URL?) {
        let f = fini
        fini = nil
        ouvert = nil
        DispatchQueue.main.async {
            self.filme = false
            f?(url)
        }
    }

    /// Ce que l'iPhone a vraiment choisi, envoyé à Jarvis avec le clip : on vérifie la qualité sur des chiffres.
    func bilan(_ rendre: @escaping ([String: String]) -> Void) {
        let r = reglages
        file.async { [weak self] in
            guard let self, let c = self.entree?.device else { return }
            let f = c.activeFormat, d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            var b = ["taille": "\(d.width)x\(d.height)", "images": String(format: "%.0f", 1 / c.activeVideoMinFrameDuration.seconds),
                     "champ": String(format: "%.1f", f.videoFieldOfView), "regroupes": f.isVideoBinned ? "oui" : "non",
                     "flou": r.portrait ? "oui" : "non", "objectif": c.localizedName]
            if let v = self.film.connection(with: .video) {
                let o = self.film.outputSettings(for: v)
                b["codec"] = "\(o[AVVideoCodecKey] ?? "?")"
                b["debit"] = "\((o[AVVideoCompressionPropertiesKey] as? [String: Any])?[AVVideoAverageBitRateKey] ?? "?")"
                b["stabilisation"] = "\(v.activeVideoStabilizationMode.rawValue)"
            }
            if let s = self.micro { b["son"] = s.multichannelAudioMode == .stereo ? "stereo" : "mono" }
            DispatchQueue.main.async { rendre(b) }
        }
    }
}

extension Camera: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async { self.filme = true }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        // Un appel ou une autre appli peut couper le film : le fichier est quand même bon si l'iPhone le dit.
        let entier = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        if error != nil { DispatchQueue.main.async { self.interrompue = true } }
        if entier { file.async { self.rendre(outputFileURL) }; return }
        // Écrit par tranches de 2 s : même cassé, il s'ouvre souvent jusqu'à la dernière. Une longue prise ne se jette pas sans regarder.
        Task {
            let duree = try? await AVURLAsset(url: outputFileURL).load(.duration)
            self.file.async { self.rendre((duree?.seconds ?? 0) > 1 ? outputFileURL : nil) }
        }
    }
}

extension Camera: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === images { ecrivain?.image(sampleBuffer); return }
        ecrivain?.son(sampleBuffer)
        ecoute?(sampleBuffer)
    }
}

/// Écrit le film image par image, seulement pour le flou portrait. Toujours appelé dans l'ordre, sur la file du direct.
final class Ecrivain {
    private let film: AVAssetWriter
    private let voieImage: AVAssetWriterInput
    private let voieSon: AVAssetWriterInput
    private var commence = false

    init(_ url: URL, images: AVCaptureVideoDataOutput, sons: AVCaptureAudioDataOutput, debit: Int, angle: CGFloat) throws {
        film = try AVAssetWriter(outputURL: url, fileType: .mov)
        film.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        var image = images.recommendedVideoSettings(forVideoCodecType: .h264, assetWriterOutputFileType: .mov) ?? [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080]
        var c = image[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
        c[AVVideoAverageBitRateKey] = debit
        image[AVVideoCompressionPropertiesKey] = c
        voieImage = AVAssetWriterInput(mediaType: .video, outputSettings: image)
        voieImage.transform = CGAffineTransform(rotationAngle: angle * .pi / 180) // le fichier dit comment le tourner, comme ceux de l'appareil photo
        voieSon = AVAssetWriterInput(mediaType: .audio, outputSettings: sons.recommendedAudioSettingsForAssetWriter(writingTo: .mov))
        for v in [voieImage, voieSon] {
            v.expectsMediaDataInRealTime = true
            guard film.canAdd(v) else { throw ErreurJarvis(message: "enregistrement impossible") }
            film.add(v)
        }
        guard film.startWriting() else { throw film.error ?? ErreurJarvis(message: "enregistrement impossible") }
    }

    func image(_ b: CMSampleBuffer) {
        guard film.status == .writing else { return } // un appel, une autre appli : l'iPhone a coupé l'écriture
        if !commence { film.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(b)); commence = true }
        if voieImage.isReadyForMoreMediaData { voieImage.append(b) }
    }

    func son(_ b: CMSampleBuffer) { if film.status == .writing, commence, voieSon.isReadyForMoreMediaData { voieSon.append(b) } }

    func finir(_ fini: @escaping (Bool) -> Void) {
        guard commence else { film.cancelWriting(); fini(false); return }
        guard film.status == .writing else { lisible(fini); return } // déjà coupée : finir une deuxième fois fermerait l'appli
        voieImage.markAsFinished()
        voieSon.markAsFinished()
        film.finishWriting { if self.film.status == .completed { fini(true) } else { self.lisible(fini) } }
    }

    /// L'écriture s'est arrêtée en route : ce qui était déjà filmé s'ouvre quand même, à deux secondes près. On le garde.
    private func lisible(_ fini: @escaping (Bool) -> Void) {
        let u = film.outputURL
        Task {
            let duree = try? await AVURLAsset(url: u).load(.duration)
            fini((duree?.seconds ?? 0) > 1)
        }
    }
}

/// Ce que voit la caméra, en entier (9:16, comme la vidéo), retourné comme un miroir pour lui seulement.
struct ApercuCamera: UIViewRepresentable {
    let camera: Camera
    /// Un appui : où dans le repère de la caméra, où sur l'écran, et s'il est long.
    var touche: (CGPoint, CGPoint, Bool) -> Void = { _, _, _ in }

    final class Vue: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var calque: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var touche: (CGPoint, CGPoint, Bool) -> Void = { _, _, _ in }
        var place: () -> Void = {}

        override func layoutSubviews() { super.layoutSubviews(); place() }
        @objc func court(_ g: UITapGestureRecognizer) { dire(g.location(in: self), false) }
        @objc func long(_ g: UILongPressGestureRecognizer) { if g.state == .began { dire(g.location(in: self), true) } }
        private func dire(_ p: CGPoint, _ long: Bool) { touche(calque.captureDevicePointConverted(fromLayerPoint: p), p, long) }
    }

    func makeUIView(context: Context) -> Vue {
        let v = Vue()
        v.backgroundColor = UIColor(white: 0.12, alpha: 1)
        v.calque.videoGravity = .resizeAspectFill
        v.calque.session = camera.session
        camera.calque = v.calque
        v.place = { [weak camera] in camera?.redresser() }
        v.touche = touche
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(Vue.court(_:))))
        v.addGestureRecognizer(UILongPressGestureRecognizer(target: v, action: #selector(Vue.long(_:))))
        return v
    }

    func updateUIView(_ v: Vue, context: Context) { v.touche = touche }
}

/// Seulement sur le faux iPhone qui vérifie l'appli avant de l'installer (essai/faux-iphone.sh) : pas de caméra là-bas.
enum Essai {
    #if targetEnvironment(simulator)
    static let actif = ProcessInfo.processInfo.arguments.contains("-essai")
    #else
    static let actif = false
    #endif
    static func demande(_ quoi: String) -> Bool { actif && ProcessInfo.processInfo.arguments.contains(quoi) }
    static var clip: URL?
    /// L'écran demandé a déjà été ouvert une fois.
    static var parti = false

    #if targetEnvironment(simulator)
    /// Combien de vidéos l'écran a vraiment montrées.
    @MainActor static var vues = 0

    /// Attend que ce soit vrai (`max` secondes au plus) : sur un Mac lent, la scène prend son temps au lieu de rater.
    @MainActor static func jusqua(_ max: Double = 60, _ vrai: @MainActor () -> Bool) async {
        let fin = Date().addingTimeInterval(max)
        while !vrai(), Date() < fin, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    /// La scène est allée au bout : le Mac peut passer à la suivante.
    static func finie() async { await API.noter(["scene": "finie"]) }

    /// Un vrai petit film (2 s, un son muet) : pour essayer le collage des prises sans caméra. Debout, il pèse 9,3 Mo : il part en plusieurs morceaux.
    /// Écrit une seule fois de chaque sorte, puis recopié : l'encodeur d'un Mac lent peut rester muet.
    static func film(vers url: URL, couche: Bool) {
        let modele = FileManager.default.temporaryDirectory.appendingPathComponent(couche ? "couche.mov" : "debout.mov")
        for _ in 0..<3 where !FileManager.default.fileExists(atPath: modele.path) {
            let essai = FileManager.default.temporaryDirectory.appendingPathComponent("en-cours.mov")
            if ecrire(essai, couche: couche) { try? FileManager.default.moveItem(at: essai, to: modele) }
        }
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.copyItem(at: modele, to: url)
    }

    private static func ecrire(_ url: URL, couche: Bool) -> Bool {
        let (large, haut) = couche ? (320, 180) : (180, 320), limite = Date().addingTimeInterval(20)
        try? FileManager.default.removeItem(at: url)
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: large, AVVideoHeightKey: haut])
        let s = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
        let images = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: large, kCVPixelBufferHeightKey as String: haut])
        w.add(v); w.add(s)
        guard w.startWriting(), let bassin = images.pixelBufferPool else { return false }
        w.startSession(atSourceTime: .zero)
        let f = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true)!
        for n in 0..<60 {
            while !v.isReadyForMoreMediaData || !s.isReadyForMoreMediaData {
                if Date() > limite { w.cancelWriting(); return false }
                usleep(2000)
            }
            var p: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, bassin, &p)
            if let p { CVPixelBufferLockBaseAddress(p, []); memset(CVPixelBufferGetBaseAddress(p)!, Int32(60 + n * 2), CVPixelBufferGetDataSize(p)); CVPixelBufferUnlockBaseAddress(p, []); images.append(p, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30)) }
            var b: CMSampleBuffer?, bloc: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 3200, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 3200, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bloc)
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: bloc!, offsetIntoDestination: 0, dataLength: 3200)
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bloc!, formatDescription: f.formatDescription, sampleCount: 1600, presentationTimeStamp: CMTime(value: CMTimeValue(n * 1600), timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &b)
            if let b { s.append(b) }
        }
        v.markAsFinished(); s.markAsFinished()
        let fin = DispatchSemaphore(value: 0)
        w.finishWriting { fin.signal() }
        guard fin.wait(timeout: .now() + 20) == .success, w.status == .completed else { return false }
        if couche { return true }
        guard let h = try? FileHandle(forWritingTo: url), let ici = try? h.seekToEnd() else { return false }
        let reste = UInt32(9_300_000 - Int(ici)) // une case vide à la fin, comme le format le permet
        var bout = withUnsafeBytes(of: reste.bigEndian) { Data($0) }
        bout.append(Data("free".utf8))
        bout.append(Data(count: Int(reste) - 8))
        try? h.write(contentsOf: bout)
        try? h.close()
        return true
    }
    #endif
}
