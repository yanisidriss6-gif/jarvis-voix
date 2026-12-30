import Foundation
import UIKit

struct Video: Decodable, Identifiable, Hashable {
    /// Une ligne du script. `q` : « camera » ou « voix », la marque du Studio (absente = pas encore marquée).
    struct Ligne: Decodable, Hashable { let t: String; let q: String? }
    /// Ce que Jarvis a déjà reçu pour cette vidéo.
    struct Recues: Decodable, Hashable { let camera: Int; let voix: Int }

    let projet: String
    let titre: String
    let script: String
    let sponsor: Bool
    let echeance: String?
    let lignes: [Ligne]?
    let prises: Recues?
    /// Ce qu'il doit savoir avant de filmer celle-ci (une tenue, un objet, un geste). Rien le plus souvent.
    let conseil: String?
    var id: String { projet }

    /// Les lignes que le Studio lui demande plutôt de dire au micro.
    var auMicro: Int { (lignes ?? []).filter { $0.q == "voix" }.count }
    var sujet: Sujet? {
        guard let l = lignes, !l.isEmpty else { return nil }
        return Sujet(projet: projet, titre: titre, phrases: l.map { Phrase(texte: $0.t, camera: $0.q != "voix") }, youtube: false, voixRecues: prises?.voix ?? 0, conseil: conseil)
    }
}

/// Une vidéo YouTube prête à tourner : ses phrases face caméra, dans l'ordre.
struct Longue: Decodable, Identifiable, Hashable {
    struct Ligne: Decodable, Hashable { let t: String; let c: String?; let g: String? }
    let projet: String
    let titre: String
    let lignes: [Ligne]
    var id: String { projet }
    var sujet: Sujet {
        Sujet(projet: projet, titre: titre, phrases: lignes.map { Phrase(texte: $0.t, chapitre: $0.c, genre: Phrase.Genre(rawValue: $0.g ?? "") ?? .dite) }, youtube: true, voixRecues: 0)
    }
}

/// Ce qu'il va filmer : une vidéo du Studio (debout) ou une vidéo YouTube (couchée).
struct Sujet: Identifiable, Hashable {
    let projet: String
    let titre: String
    let phrases: [Phrase]
    let youtube: Bool
    let voixRecues: Int
    var conseil: String? = nil
    var id: String { projet }
}

private struct ReponseListe: Decodable { let videos: [Video]; let longs: [Longue]? }
private struct ReponseHooks: Decodable { let hooks: [Hook] }
private struct ReponseLien: Decodable { let url: String }
private struct ReponseMorceau: Decodable { let octets: Int?; let fini: Bool?; let enCours: Bool?; let erreur: String? }
private struct ReponseEnvoi: Decodable { let recues: [Int]?; let octets: [String: Int]?; let fini: Bool? }
private struct ReponsePrise: Decodable { let attendHook: Bool?; let erreur: String? }
private struct ReponseErreur: Decodable { let erreur: String? }

struct ErreurJarvis: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Jarvis a compris, et il dit non (vidéo déjà partie…) : insister tout de suite ne sert à rien. `plusTard` : ça peut se débloquer.
struct RefusJarvis: Error { let message: String; var plusTard = false }

/// Mêmes routes que le web (public/app.js, televerser) : une prise = un POST, on saute celles déjà reçues.
enum API {
    static func requete(_ chemin: String, methode: String = "GET") throws -> URLRequest {
        let c = Config.shared
        guard c.relie, let url = URL(string: c.adresse + chemin) else { throw ErreurJarvis(message: "Appli pas reliée à Jarvis") }
        var r = URLRequest(url: url)
        r.httpMethod = methode
        r.setValue(c.jeton, forHTTPHeaderField: "x-jarvis-appli")
        r.timeoutInterval = 30
        return r
    }

    private static func verifier(_ data: Data, _ rep: URLResponse) throws {
        guard let h = rep as? HTTPURLResponse else { return }
        if h.statusCode == 401 { throw ErreurJarvis(message: "Jarvis ne reconnaît plus l'appli : Studio → « Relier l'appli »") }
        if h.statusCode >= 300 {
            let e = (try? JSONDecoder().decode(ReponseErreur.self, from: data))?.erreur
            throw ErreurJarvis(message: e ?? "Jarvis a répondu \(h.statusCode)")
        }
    }

    /// Ses vidéos à tourner, et ses vidéos YouTube.
    static func videos() async throws -> (videos: [Video], longues: [Longue]) {
        let (data, rep) = try await URLSession.shared.data(for: try requete("/api/appli/scripts"))
        try verifier(data, rep)
        let r = try JSONDecoder().decode(ReponseListe.self, from: data)
        garder("videos", data)
        return (r.videos, r.longs ?? [])
    }

    /// La dernière liste reçue : à l'écran tout de suite à l'ouverture, et sans réseau il peut quand même filmer.
    static func gardes() -> (videos: [Video], longues: [Longue], hooks: [Hook]) {
        let v = relu("videos", ReponseListe.self)
        return (v?.videos ?? [], v?.longs ?? [], relu("hooks", ReponseHooks.self)?.hooks ?? [])
    }
    private static func place(_ nom: String) -> URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("\(nom).json") }
    private static func garder(_ nom: String, _ data: Data) { try? data.write(to: place(nom), options: .atomic) }
    private static func relu<T: Decodable>(_ nom: String, _ t: T.Type) -> T? { (try? Data(contentsOf: place(nom))).flatMap { try? JSONDecoder().decode(t, from: $0) } }

    /// Les vidéos automatiques qui attendent son hook, dans l'ordre de son écran « Automatiques ».
    static func hooks() async throws -> [Hook] {
        var demande = try requete("/api/appli/hooks")
        demande.timeoutInterval = 8 // il attend devant la caméra : sans réponse, on prend la liste gardée sur l'iPhone
        let (data, rep) = try await URLSession.shared.data(for: demande)
        try verifier(data, rep)
        let r = try JSONDecoder().decode(ReponseHooks.self, from: data).hooks
        garder("hooks", data)
        return r
    }

    /// La vidéo finie qui attend son hook : un lien pour le lecteur.
    static func video(_ projet: String) async throws -> URL {
        let (data, rep) = try await URLSession.shared.data(for: try requete("/api/appli/video?projet=\(encode(projet))"))
        try verifier(data, rep)
        guard let u = URL(string: Config.shared.adresse + (try JSONDecoder().decode(ReponseLien.self, from: data)).url) else { throw ErreurJarvis(message: "Vidéo introuvable") }
        return u
    }

    /// Une panne, dite simplement.
    static func dire(_ e: Error) -> String {
        guard let u = e as? URLError else { return e.localizedDescription }
        switch u.code {
        case .notConnectedToInternet: return "Ton iPhone n'a pas de réseau."
        // L'adresse de Jarvis n'existe que quand Tailscale est allumé sur l'iPhone.
        case .cannotFindHost, .dnsLookupFailed: return "Tailscale est éteint sur ton iPhone : ouvre-le et allume-le."
        default: return "Jarvis ne répond pas : regarde ton réseau, ou si le PC est allumé."
        }
    }

    // MARK: une vidéo, par morceaux

    /// Le fichier tel qu'il a été filmé, sans le recompresser. Jarvis dit ce qu'il a déjà : on reprend là, même si l'appli a été fermée.
    static func envoyer(_ c: Envois.Colis, avance: @escaping (Double) -> Void) async throws {
        let total = (try FileManager.default.attributesOfItem(atPath: c.url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard total > 0 else { return }
        let h = try FileHandle(forReadingFrom: c.url)
        defer { try? h.close() }
        guard var de = try await dejaLa(c, total) else { return }
        var immobile = 0
        while true {
            guard FileManager.default.fileExists(atPath: c.url.path) else { return } // « Refaire » pendant l'envoi : la prise refusée s'arrête là, elle n'arrive jamais entière
            avance(Double(de) / Double(total))
            try h.seek(toOffset: UInt64(de))
            let bout = try h.read(upToCount: c.genre == .hook ? 4_000_000 : 8_000_000) ?? Data()
            var r = try requete(chemin(c, de, total), methode: "POST")
            r.setValue("video/quicktime", forHTTPHeaderField: "Content-Type")
            r.timeoutInterval = 120
            let (data, rep) = try await URLSession.shared.upload(for: r, from: bout)
            let j = try? JSONDecoder().decode(ReponseMorceau.self, from: data), code = (rep as? HTTPURLResponse)?.statusCode ?? 0
            if code == 400 || (code == 409 && j?.octets == nil) { throw RefusJarvis(message: j?.erreur ?? "Jarvis a refusé cette vidéo") }
            if code != 409 { try verifier(data, rep) }
            if j?.fini == true { avance(1); return }
            let suite = min(j?.octets ?? de + bout.count, total)
            immobile = suite == de ? immobile + 1 : 0
            guard immobile < 3 else { throw ErreurJarvis(message: "Envoi bloqué") }
            if j?.enCours == true { try await Task.sleep(nanoseconds: 2_000_000_000) }
            de = suite
        }
    }

    private static func chemin(_ c: Envois.Colis, _ de: Int, _ total: Int) -> String {
        let p = encode(c.projet)
        switch c.genre {
        case .hook: return "/api/studio/autos/hooks?projet=\(p)&envoi=app\(c.le)&de=\(de)&total=\(total)&le=\(c.le)"
        case .cam: return "/api/studio/facecam?projet=\(p)&envoi=\(c.le)&part=0&total=1&debut=\(de)&taille=\(total)"
        case .long: return "/api/long/morceau?projet=\(p)&envoi=lg-app\(c.le)&de=\(de)&total=\(total)"
        }
    }

    /// Une prise déjà commencée : où reprendre ? nil = elle est déjà entièrement rangée.
    private static func dejaLa(_ c: Envois.Colis, _ total: Int) async throws -> Int? {
        guard c.genre == .cam else { return 0 }
        let (data, rep) = try await URLSession.shared.data(for: try requete("/api/studio/envoi?projet=\(encode(c.projet))&envoi=\(c.le)"))
        try verifier(data, rep)
        let r = try JSONDecoder().decode(ReponseEnvoi.self, from: data)
        return r.fini == true ? nil : min(r.octets?["0"] ?? 0, total)
    }

    /// Son bouton « Lance le montage », le même que dans le Studio.
    static func lancer(_ projet: String) async throws {
        var r = try requete("/api/studio/lancer?projet=\(encode(projet))", methode: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("{}".utf8)
        let (data, rep) = try await URLSession.shared.data(for: r)
        if let h = rep as? HTTPURLResponse, h.statusCode == 400 || h.statusCode == 409 {
            throw RefusJarvis(message: (try? JSONDecoder().decode(ReponseErreur.self, from: data))?.erreur ?? "Le montage n'a pas pu partir", plusTard: h.statusCode == 409)
        }
        try verifier(data, rep)
    }

    #if targetEnvironment(simulator)
    /// Ce que le faux iPhone a mesuré sur ses écrans, pour le faux Jarvis.
    static func noter(_ n: [String: Any]) async {
        guard var r = try? requete("/api/appli/ping", methode: "POST") else { return }
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["note": n])
        _ = try? await URLSession.shared.data(for: r)
    }
    #endif

    static func ping() async {
        guard Config.shared.relie, var r = try? requete("/api/appli/ping", methode: "POST") else { return }
        var corps: [String: Any] = ["version": (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"]
        if let d = Signature.expiration { corps["expire"] = ISO8601DateFormatter().string(from: d) }
        // Ce que l'iPhone a vraiment filmé la dernière fois (taille, images par seconde, débit…) : la qualité se vérifie sur des chiffres.
        if let b = UserDefaults.standard.dictionary(forKey: "bilan") { corps["camera"] = b }
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: corps)
        _ = try? await URLSession.shared.data(for: r)
    }

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }

    /// Envoie les prises dans l'ordre. Renvoie true si Jarvis attend le hook avant de monter.
    static func envoyer(projet: String, envoi: String, fichiers: [URL], progres: @escaping (Int, Int) -> Void) async throws -> Bool {
        // Laisse finir l'envoi si Yanis quitte l'appli juste après « Envoyer ».
        let tache = await UIApplication.shared.beginBackgroundTask(withName: "envoi", expirationHandler: nil)
        defer { Task { @MainActor in UIApplication.shared.endBackgroundTask(tache) } }

        var recues: [Int] = []
        if let r = try? requete("/api/studio/envoi?projet=\(encode(projet))&envoi=\(encode(envoi))"),
           let res = try? await URLSession.shared.data(for: r) {
            recues = (try? JSONDecoder().decode(ReponseEnvoi.self, from: res.0))?.recues ?? []
        }
        var attendHook = false
        for (i, f) in fichiers.enumerated() {
            progres(i + 1, fichiers.count)
            if recues.contains(i) { continue }
            var r = try requete("/api/studio/facecam?projet=\(encode(projet))&envoi=\(encode(envoi))&part=\(i)&total=\(fichiers.count)&voix=1&micro=1", methode: "POST")
            r.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
            r.timeoutInterval = 600
            let (data, rep) = try await URLSession.shared.upload(for: r, fromFile: f)
            try verifier(data, rep)
            if (try? JSONDecoder().decode(ReponsePrise.self, from: data))?.attendHook == true { attendHook = true }
        }
        return attendHook
    }
}
