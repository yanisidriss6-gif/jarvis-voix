// Jarvis Voix : enregistrer sa voix comme dans CapCut, avec le vrai micro de l'iPhone (qualité Dictaphone),
// et l'envoyer direct au Studio de Jarvis. SON BRUT : aucun traitement, aucun filtre.
import SwiftUI

@main
struct JarvisVoixApp: App {
    @StateObject private var config = Config.shared

    var body: some Scene {
        WindowGroup {
            Group {
                if config.relie { ListeVideos() } else { EcranRelier() }
            }
            .environmentObject(config)
            .preferredColorScheme(.dark)
            .onOpenURL { url in _ = config.relier(url: url) }
            .task { await API.ping() }
        }
    }
}

/// Adresse de Jarvis + jeton de l'appli, reçus d'un tap sur « Relier l'appli » dans le Studio.
final class Config: ObservableObject {
    static let shared = Config()
    @Published private(set) var adresse: String
    @Published private(set) var jeton: String

    private init() {
        adresse = UserDefaults.standard.string(forKey: "adresse") ?? ""
        jeton = UserDefaults.standard.string(forKey: "jeton") ?? ""
    }

    var relie: Bool { !adresse.isEmpty && !jeton.isEmpty }

    /// jarvisvoix://relier?adresse=https://…&jeton=…
    func relier(url: URL) -> Bool {
        guard url.scheme == "jarvisvoix",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let a = items.first(where: { $0.name == "adresse" })?.value, a.hasPrefix("https://"),
              let j = items.first(where: { $0.name == "jeton" })?.value, !j.isEmpty else { return false }
        adresse = a.hasSuffix("/") ? String(a.dropLast()) : a
        jeton = j
        UserDefaults.standard.set(adresse, forKey: "adresse")
        UserDefaults.standard.set(jeton, forKey: "jeton")
        Task { await API.ping() }
        return true
    }

    func oublier() {
        adresse = ""; jeton = ""
        UserDefaults.standard.removeObject(forKey: "adresse")
        UserDefaults.standard.removeObject(forKey: "jeton")
    }
}

struct EcranRelier: View {
    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "waveform").font(.system(size: 64, weight: .bold)).foregroundStyle(.yellow)
            Text("Jarvis Voix").font(.largeTitle.bold())
            Text("Une seule fois : ouvre Jarvis → Studio → « Relier l'appli ».\nL'appli s'ouvre toute seule, c'est fini.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 30)
            Spacer()
            Text(Signature.texte).font(.footnote).foregroundStyle(.secondary).padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}

/// Date d'expiration de la signature (SideStore la renouvelle seul tous les 7 jours) : envoyée à Jarvis, qui prévient
/// Yanis seulement si le renouvellement a raté.
enum Signature {
    static let expiration: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let s = String(data: data, encoding: .isoLatin1),
              let debut = s.range(of: "<?xml"), let fin = s.range(of: "</plist>"),
              let xml = String(s[debut.lowerBound..<fin.upperBound]).data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }()

    static var texte: String {
        guard let d = expiration else { return "" }
        let jours = Int(ceil(d.timeIntervalSinceNow / 86400))
        return jours > 0 ? "Valable encore \(jours) j (renouvelée toute seule)" : "Expirée : ouvre SideStore → Refresh All"
    }
}
