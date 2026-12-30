// Vérifie que « le texte suit sa voix » (JarvisVoix/Fil.swift) répond exactement comme le banc d'essai de Jarvis, sur des phrases
// inventées, dites avec des ratés : mots avalés, phrases redites, retours au début. Un seul écart = l'appli n'est pas fabriquée.
import Foundation

struct Tout: Decodable { let decoupes: [Decoupe]; let cas: [Cas] }
struct Decoupe: Decodable { let t: String; let m: String }
struct Cas: Decodable { let texte: String; let mots: String; let etapes: [Etape] }
struct Etape: Decodable { let a: Int?; let d: String?; let o: Int? }

let tout = try JSONDecoder().decode(Tout.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
var ratees = 0, faites = 0

for x in tout.decoupes {
    faites += 1
    let m = Mots.simples(x.t).joined(separator: " ")
    if m != x.m { ratees += 1; print("Mots : « \(x.t) » → « \(m) » au lieu de « \(x.m) »") }
    // Chaque mot est bien à sa place dans le texte affiché.
    for p in Mots.places(x.t) where Mots.simples((x.t as NSString).substring(with: p.plage)) != [p.mot] { ratees += 1; print("Place : \(p) dans « \(x.t) »") }
}
for (n, c) in tout.cas.enumerated() {
    let mots = Mots.simples(c.texte)
    if mots.joined(separator: " ") != c.mots { ratees += 1; print("Texte \(n) : pas les mêmes mots") }
    var fil = Fil(mots)
    for (k, e) in c.etapes.enumerated() {
        if let a = e.a { fil.aller(a) }
        guard let d = e.d, let o = e.o else { continue }
        faites += 1
        let ou = fil.entendre(d.split(separator: " ").map(String.init))
        if ou != o { ratees += 1; if ratees < 20 { print("Texte \(n), étape \(k) : \(ou) au lieu de \(o) après « \(d.suffix(60)) »") }; fil.aller(o) }
    }
}
print("\(faites) étapes, \(ratees) écarts")
exit(ratees == 0 ? 0 : 1)
