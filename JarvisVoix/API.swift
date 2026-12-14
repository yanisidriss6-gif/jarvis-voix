import Foundation
import UIKit

struct Video: Decodable, Identifiable, Hashable {
    let projet: String
    let titre: String
    let script: String
    let sponsor: Bool
    let echeance: String?
    var id: String { projet }
}

private struct ReponseListe: Decodable { let videos: [Video] }
private struct ReponseEnvoi: Decodable { let recues: [Int]? }
private struct ReponsePrise: Decodable { let attendHook: Bool?; let erreur: String? }
private struct ReponseErreur: Decodable { let erreur: String? }

struct ErreurJarvis: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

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

    static func videos() async throws -> [Video] {
        let (data, rep) = try await URLSession.shared.data(for: try requete("/api/appli/scripts"))
        try verifier(data, rep)
        return try JSONDecoder().decode(ReponseListe.self, from: data).videos
    }

    static func ping() async {
        guard Config.shared.relie, var r = try? requete("/api/appli/ping", methode: "POST") else { return }
        var corps: [String: String] = ["version": (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"]
        if let d = Signature.expiration { corps["expire"] = ISO8601DateFormatter().string(from: d) }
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
