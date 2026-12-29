import Foundation

/// « Où en est-il dans son texte ? » Les derniers mots entendus sont comparés à tout le script : il peut sauter une phrase,
/// la redire, repartir du début, le texte le retrouve (au bon endroit 99 fois sur 100 à l'essai).
/// Le même calcul existe en JavaScript (banc d'essai de Jarvis) : essai/main.swift vérifie qu'ils répondent pareil, mot pour mot.
struct Fil {
    private struct Mot { let lettres: [UInt8]; let poids: Double }

    /// Les petits mots reviennent partout : ils comptent trois fois moins.
    private static let petits = Set("a au aux avec c ca ce ces cette d dans de des donc du elle elles en es est et eu ils il j je l la le les leur lui m ma mais me mes moi mon n ne nos notre nous on ont ou par pas plus pour qu que qui s sa sans se ses si son sont sur t ta te tes toi ton tu un une va vos votre vous y".split(separator: " ").map(String.init))
    private static let queue = 7        // on compare les 7 derniers mots entendus
    private static let saut = 0.45      // un mot sauté ou ajouté coûte ça

    private let mots: [Mot]
    /// Le dernier mot dit (-1 = rien encore).
    private(set) var ou = -1

    init(_ texte: [String]) {
        mots = texte.map { Mot(lettres: Array($0.utf8), poids: Fil.petits.contains($0) || $0.utf8.count < 3 ? 0.35 : 1) }
    }

    mutating func aller(_ i: Int) { ou = min(max(i, -1), mots.count - 1) }

    /// Les mots reconnus depuis le début de la prise (déjà passés par `Mots.simples`). Rend le numéro du dernier mot dit.
    @discardableResult
    mutating func entendre(_ dits: [String]) -> Int {
        // Le tout dernier mot est souvent encore faux (l'iPhone hésite) : s'il ne ressemble à rien, on se cale sur celui d'avant.
        for sans in 0...2 where dits.count > sans {
            if caler(dits.dropLast(sans).suffix(Fil.queue).map { Array($0.utf8) }) { break }
        }
        return ou
    }

    private mutating func caler(_ q: [[UInt8]]) -> Bool {
        guard let dernier = q.last else { return false }
        var mieux: (e: Int, net: Double)?
        for e in mots.indices where Fil.vaut(dernier, mots[e]) > 0 { // tout le texte : il peut recommencer du début sans rien toucher
            let s = note(q, e), d = e - ou, besoin: Double
            switch d {
            case 0...5: besoin = 0.35
            case 6...12: besoin = 1.6
            case -3 ... -1: besoin = 0.9
            default: besoin = abs(d) <= 60 ? 2.3 : 2.7
            }
            guard s >= besoin else { continue }
            let net = s - 0.02 * Double(min(40, abs(d - 1))) - (d < 0 ? 0.25 : 0)
            if mieux == nil || net > mieux!.net { mieux = (e, net) }
        }
        guard let m = mieux else { return false }
        ou = m.e
        return true
    }

    /// Note de « il vient de dire le mot e » : les derniers mots entendus, en remontant, face aux mots écrits qui finissent en e.
    private func note(_ q: [[UInt8]], _ e: Int) -> Double {
        let l = min(Fil.queue + 3, e + 1)
        var avant = (0...l).map { -Fil.saut * Double($0) }, top = 0.0
        for i in 1...q.count {
            var ici = [-Fil.saut * Double(i)]
            for j in 1...l {
                let v = Fil.vaut(q[q.count - i], mots[e - j + 1])
                let pareil = v > 0 ? avant[j - 1] + v : avant[j - 1] - Fil.saut * 1.6
                let x = max(pareil, max(avant[j] - Fil.saut, ici[j - 1] - Fil.saut))
                ici.append(x)
                if x > top { top = x }
            }
            avant = ici
        }
        return top
    }

    /// Ce que vaut « ce mot entendu est ce mot écrit » : presque pareil compte les deux tiers.
    private static func vaut(_ dit: [UInt8], _ ecrit: Mot) -> Double {
        if dit == ecrit.lettres { return ecrit.poids }
        let n = min(dit.count, ecrit.lettres.count)
        guard n >= 4 else { return 0 }
        let max = n >= 7 ? 2 : 1
        return ecart(dit, ecrit.lettres, max) <= max ? ecrit.poids * 0.66 : 0
    }

    /// Nombre de lettres à changer pour passer d'un mot à l'autre, arrêté dès que ça dépasse `max`.
    private static func ecart(_ a: [UInt8], _ b: [UInt8], _ max: Int) -> Int {
        if abs(a.count - b.count) > max { return max + 1 }
        var avant = Array(0...b.count)
        for i in 1...a.count {
            var ici = [i], petit = i
            for j in 1...b.count {
                let v = Swift.min(avant[j] + 1, ici[j - 1] + 1, avant[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                ici.append(v)
                petit = Swift.min(petit, v)
            }
            if petit > max { return max + 1 }
            avant = ici
        }
        return avant[b.count]
    }
}

/// Un texte découpé en mots comparables : sans accents, sans majuscules, « l'IA » = « l » et « ia ».
enum Mots {
    /// Chaque mot, et sa place exacte dans le texte affiché.
    static func places(_ texte: String) -> [(mot: String, plage: NSRange)] {
        var sortie: [(mot: String, plage: NSRange)] = [], cours = "", debut = 0, place = 0
        for c in texte {
            let simple = lettres(c)
            if !simple.isEmpty {
                if cours.isEmpty { debut = place }
                cours += simple
            } else if !cours.isEmpty {
                sortie.append((mot: cours, plage: NSRange(location: debut, length: place - debut)))
                cours = ""
            }
            place += c.utf16.count
        }
        if !cours.isEmpty { sortie.append((mot: cours, plage: NSRange(location: debut, length: place - debut))) }
        return sortie
    }

    static func simples(_ texte: String) -> [String] { places(texte).map(\.mot) }

    /// « É » → « e », « œ » → « oe », « ! » → rien (il sépare deux mots).
    private static func lettres(_ c: Character) -> String {
        let s = String(c).lowercased().replacingOccurrences(of: "œ", with: "oe").replacingOccurrences(of: "æ", with: "ae")
        var r = ""
        for u in s.decomposedStringWithCanonicalMapping.unicodeScalars where !(0x300...0x36F).contains(u.value) {
            guard (97...122).contains(u.value) || (48...57).contains(u.value) else { return "" }
            r.unicodeScalars.append(u)
        }
        return r
    }
}
