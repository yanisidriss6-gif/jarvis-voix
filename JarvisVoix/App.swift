// Jarvis Voix : filmer et enregistrer sa voix avec la vraie caméra et le vrai micro de l'iPhone (qualité de l'appareil photo et du
// Dictaphone), et l'envoyer direct au Studio de Jarvis. IMAGE ET SON BRUTS : aucun traitement, aucun filtre.
import SwiftUI
import UIKit

@main
struct JarvisVoixApp: App {
    @UIApplicationDelegateAdaptor(Delegue.self) private var delegue
    @StateObject private var config = Config.shared

    var body: some Scene {
        WindowGroup {
            Group {
                if config.relie { ListeVideos() } else { EcranRelier() }
            }
            .environmentObject(config)
            .preferredColorScheme(.dark)
            .onOpenURL { url in
                // Un bouton de Jarvis ouvre directement la caméra : jarvisvoix://filmer?projet=… (une vidéo du Studio), jarvisvoix://hooks (tous ses hooks)
                // ou jarvisvoix://hooks?projet=…&titre=…&phrase=… (celui de la vidéo qu'il regardait, puis les autres).
                let infos = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                func info(_ n: String) -> String? { infos.first { $0.name == n }?.value }
                if url.host == "hooks" {
                    let titre = info("titre") ?? "", phrase = info("phrase") ?? ""
                    if let projet = info("projet") { config.hook = Hook(projet: projet, titre: titre, phrase: phrase) } else { config.hook = nil }
                    config.filmer = true
                }
                else if url.host == "filmer" { config.ouvrir = info("projet") }
                else { _ = config.relier(url: url) }
            }
            .task { await API.ping(); Envois.shared.partir() }
        }
    }
}

/// L'appli est debout partout, sauf pour une vidéo YouTube (couchée).
final class Delegue: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Orientation.permise }
}

@MainActor
enum Orientation {
    private(set) static var permise: UIInterfaceOrientationMask = .portrait

    static func mettre(_ m: UIInterfaceOrientationMask) {
        guard m != permise else { return }
        permise = m
        for s in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for w in s.windows {
                var c = w.rootViewController
                while let x = c { x.setNeedsUpdateOfSupportedInterfaceOrientations(); c = x.presentedViewController }
            }
            s.requestGeometryUpdate(.iOS(interfaceOrientations: m)) { _ in }
        }
    }
}

/// Adresse de Jarvis + jeton de l'appli, reçus d'un tap sur « Relier l'appli » dans le Studio.
final class Config: ObservableObject {
    static let shared = Config()
    @Published private(set) var adresse: String
    @Published private(set) var jeton: String
    @Published var filmer = false
    /// Le hook qu'il veut filmer en premier.
    @Published var hook: Hook?
    /// La vidéo que Jarvis demande d'ouvrir.
    @Published var ouvrir: String?

    private init() {
        adresse = UserDefaults.standard.string(forKey: "adresse") ?? ""
        jeton = UserDefaults.standard.string(forKey: "jeton") ?? ""
        #if targetEnvironment(simulator)
        // Le faux iPhone qui vérifie l'appli parle à un faux Jarvis, sur la même machine.
        if Essai.actif {
            adresse = "http://127.0.0.1:8099"; jeton = "essai"; filmer = Essai.demande("-hooks")
            if Essai.demande("-refaire") { hook = Hook(projet: "essai-1", titre: "Un", phrase: "Si t'as un balcon, tu dois absolument connaître cette plante.") }
            else if filmer { hook = Hook(projet: "essai-2", titre: "", phrase: "") }
        }
        #endif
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

/// Date d'expiration de la signature (7 jours avec un compte Apple gratuit) : envoyée à Jarvis, qui la renouvelle quand l'iPhone
/// est branché au PC.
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
        if jours <= 0 { return "À renouveler : branche l'iPhone au PC" }
        return jours <= 2 ? "Encore \(jours) j : branche l'iPhone au PC, Jarvis la renouvelle" : "Valable encore \(jours) j"
    }
}
