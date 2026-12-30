import SwiftUI
import UIKit

/// Le texte à dire, et l'endroit où il en est. Ce qu'il a dit s'efface, la ligne qu'il lit reste en haut, collée sous l'objectif :
/// ses yeux ne bougent presque pas. Son doigt garde toujours la main.
@MainActor
final class Suivi: NSObject, ObservableObject, UIScrollViewDelegate {
    /// Le dernier mot dit (-1 = rien encore).
    @Published private(set) var mot = -1
    private(set) var phrases: [String] = []

    private var fil = Fil([])
    private var places: [[NSRange]] = []    // les mots de chaque phrase, à leur place dedans
    private var premiers: [Int] = []        // le numéro du premier mot de chaque phrase
    private var phraseDe: [Int] = []        // la phrase de chaque mot
    private var vus: Set<Int> = []          // les mots entendus pendant cette prise
    private weak var vue: VueTexte?
    private var taille: CGFloat = 30, hauteur: CGFloat = 0
    private var doigt = false
    private var reste = 0.0
    /// Il lit toujours un peu en avance sur ce que l'iPhone vient d'entendre.
    private let avance = 2

    // MARK: le texte

    func poser(_ p: [String]) {
        phrases = p.map(Suivi.colle)
        places = []; premiers = []; phraseDe = []
        var mots: [String] = []
        for (i, x) in phrases.enumerated() {
            let m = Mots.places(x)
            premiers.append(mots.count)
            places.append(m.map(\.plage))
            mots += m.map(\.mot)
            phraseDe += Array(repeating: i, count: m.count)
        }
        fil = Fil(mots)
        mot = -1
        vus = []
        remettre()
    }

    /// Jamais un « ? » tout seul au début d'une ligne : il reste collé à son mot.
    nonisolated static func colle(_ s: String) -> String {
        ["?", "!", ":", ";", "»"].reduce(s) { $0.replacingOccurrences(of: " " + $1, with: "\u{00A0}" + $1) }.replacingOccurrences(of: "« ", with: "«\u{00A0}")
    }

    /// Le texte, ce qui est déjà dit, et la bonne ligne en haut. Aussi quand l'écran change de forme.
    private func remettre() {
        guard let v = vue, v.bounds.width > 50 else { return }
        v.ecrire(phrases, places, taille: taille)
        v.contentInset.bottom = max(0, hauteur - taille * 2.6) // la dernière phrase monte elle aussi jusqu'en haut
        colorier()
        defiler(anime: false)
    }

    func vueNeuve() -> VueTexte {
        let v = VueTexte()
        v.neuve = { [weak self] in self?.remettre() }
        v.showsVerticalScrollIndicator = false
        v.contentInsetAdjustmentBehavior = .never
        v.delegate = self
        v.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toucher(_:))))
        v.accessibilityIdentifier = "texte"
        vue = v
        return v
    }

    func regler(taille t: CGFloat, hauteur h: CGFloat) {
        guard t != taille || h != hauteur else { return }
        taille = t
        hauteur = h
        remettre()
    }

    // MARK: où il en est

    /// Une prise commence : on oublie ce qui a été entendu avant, le texte ne bouge pas.
    func commencer() { vus = []; reste = 0 }

    func entendu(_ dits: [String]) {
        guard !doigt else { return }
        let avant = fil.ou, ici = fil.entendre(dits)
        if ici > avant, ici - avant <= 6 { for k in (avant + 1)...ici { vus.insert(k) } } else if ici >= 0 { vus.insert(ici) }
        if ici != mot { placer(ici) }
    }

    /// Sans la dictée : il avance de `n` mots, pendant qu'il parle.
    func avancer(_ n: Double) {
        guard !doigt else { return }
        reste += n
        let k = Int(reste)
        guard k > 0 else { return }
        reste -= Double(k)
        fil.aller(fil.ou + k)
        placer(fil.ou)
    }

    /// Repartir du début d'une phrase.
    func aller(phrase i: Int) {
        guard let m = phraseDe.firstIndex(of: i) else { return }
        fil.aller(m - 1)
        placer(m - 1)
    }

    /// La phrase qu'il est en train de dire (ou qu'il va dire).
    var phrase: Int { phraseDe.isEmpty ? 0 : phraseDe[min(max(mot + 1, 0), phraseDe.count - 1)] }

    /// Il a dit la dernière phrase.
    var fini: Bool { !phraseDe.isEmpty && mot >= phraseDe.count - 2 }

    /// Les phrases dites pendant cette prise : plus de la moitié de leurs mots a été entendue.
    var dites: Set<Int> {
        var n: [Int: Int] = [:]
        for k in vus where phraseDe.indices.contains(k) { n[phraseDe[k], default: 0] += 1 }
        return Set(n.filter { Double($0.value) >= Double(places[$0.key].count) * 0.55 }.keys)
    }

    /// Ses mots un peu rares, pour aider la dictée (100 au plus).
    var aide: [String] {
        var deja: Set<String> = []
        let mots = phrases.joined(separator: " ").components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 5 }
        return Array(mots.filter { deja.insert($0.lowercased()).inserted }.sorted { ($0.first?.isUppercase ?? false) && !($1.first?.isUppercase ?? false) }.prefix(100))
    }

    private func placer(_ i: Int) {
        mot = i
        colorier()
        defiler(anime: true)
    }

    private func colorier() {
        for (k, p) in (vue?.phrases ?? []).enumerated() where premiers.indices.contains(k) { p.dire(mot + 1 - premiers[k]) }
    }

    /// En haut du cadre, toujours une ligne entière : celle qu'il vient de dire, puis la sienne dès qu'il arrive au bout.
    /// Le prochain mot à dire ne sort donc jamais du cadre, et la suite est déjà sous ses yeux.
    private func defiler(anime: Bool) {
        guard let v = vue, !phraseDe.isEmpty, !doigt, let ici = haut(du: mot + 1), let bientot = haut(du: mot + 1 + (mot >= 0 ? avance : 0)) else { return }
        var ligne = ici
        if bientot < ici + 1 {
            var k = mot
            while k >= 0, let h = haut(du: k) {
                if h < ici - 1 { ligne = h; break }
                k -= 1
            }
        }
        let y = ligne < taille ? 0 : ligne - VueTexte.fondu
        guard abs(y - v.contentOffset.y) > 3 else { return }
        let bouger = { v.contentOffset = CGPoint(x: 0, y: y) }
        if anime { UIView.animate(withDuration: 0.4, delay: 0, options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState], animations: bouger) } else { bouger() }
    }

    /// Le haut de la ligne d'un mot, dans tout le texte.
    private func haut(du m: Int) -> CGFloat? {
        let i = min(max(m, 0), phraseDe.count - 1)
        guard let v = vue, i >= 0, v.phrases.indices.contains(phraseDe[i]) else { return nil }
        let p = v.phrases[phraseDe[i]]
        return p.frame.minY + p.ligne(i - premiers[phraseDe[i]])
    }

    #if targetEnvironment(simulator)
    /// Où se trouve, à l'écran et à cet instant, le prochain mot à lire (en hauteurs de lettre depuis le haut du cadre).
    /// Le faux iPhone vérifie qu'il ne sort jamais du haut du cadre, ni ne traîne en bas.
    var ligneALire: Double? {
        guard let v = vue, let h = haut(du: mot + 1) else { return nil }
        return Double((h - (v.layer.presentation()?.bounds.minY ?? v.contentOffset.y)) / taille)
    }
    #endif

    // MARK: son doigt

    /// Il touche une phrase : elle devient celle d'où il repart.
    @objc private func toucher(_ g: UITapGestureRecognizer) {
        guard let v = vue, let i = motA(g.location(in: v)) else { return }
        aller(phrase: phraseDe[i])
    }

    func scrollViewWillBeginDragging(_ v: UIScrollView) { doigt = true }
    func scrollViewDidEndDragging(_ v: UIScrollView, willDecelerate: Bool) { if !willDecelerate { lacher(v) } }
    func scrollViewDidEndDecelerating(_ v: UIScrollView) { lacher(v) }

    /// Il a fait défiler le texte : il repart de la ligne qu'il a mise en haut.
    private func lacher(_ v: UIScrollView) {
        doigt = false
        guard let i = motA(CGPoint(x: 16, y: v.contentOffset.y + (v.contentOffset.y > 4 ? taille * 1.9 : taille * 0.8))) else { return }
        fil.aller(i - 1)
        mot = fil.ou
        colorier()
    }

    /// Le mot sous ce point (entre deux phrases : le premier de la suivante).
    private func motA(_ p: CGPoint) -> Int? {
        guard let v = vue, !phraseDe.isEmpty, !v.phrases.isEmpty else { return nil }
        var k = v.phrases.lastIndex { $0.frame.minY <= p.y } ?? 0
        if p.y > v.phrases[k].frame.maxY, k + 1 < v.phrases.count { k += 1 }
        guard !places[k].isEmpty else { return min(premiers[k], phraseDe.count - 1) }
        let f = v.phrases[k].frame
        return premiers[k] + v.phrases[k].mot(CGPoint(x: p.x - f.minX, y: p.y - f.minY))
    }
}

/// Le texte à l'écran : une petite vue par phrase, dessinée par nous. Avec la zone de texte toute faite d'Apple, chaque mot effacé
/// remettait le défilement où il était : le texte n'avançait plus, et « Refaire » ne le ramenait pas (vu sur le faux iPhone).
final class VueTexte: UIScrollView {
    fileprivate private(set) var phrases: [VuePhrase] = []
    /// La largeur a changé (écran qui s'ouvre, iPhone tourné) : le texte est à refaire.
    fileprivate var neuve: () -> Void = {}
    private var large: CGFloat = 0
    /// Le haut du cadre s'efface sur cette hauteur : une ligne qui s'en va disparaît doucement, jamais coupée net.
    static let fondu: CGFloat = 8

    fileprivate func ecrire(_ textes: [String], _ mots: [[NSRange]], taille: CGFloat) {
        phrases.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 10
        phrases = zip(textes, mots).map { t, m in
            let p = VuePhrase(t, m, taille: taille, large: bounds.width - 28)
            p.frame.origin = CGPoint(x: 14, y: y)
            y += p.frame.height + taille * 0.45
            addSubview(p)
            return p
        }
        contentSize = CGSize(width: bounds.width, height: y)
        elaguer()
    }

    /// Une vidéo YouTube a plus de cent phrases : seules celles qui sont proches de l'écran sont dessinées.
    private func elaguer() {
        let proche = bounds.insetBy(dx: 0, dy: -2 * bounds.height)
        for p in phrases { p.isHidden = !p.frame.intersects(proche) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != large { large = bounds.width; neuve() } else { elaguer() }
    }
}

/// Une phrase : ses mots gardent leur place quoi qu'il arrive à leur couleur.
private final class VuePhrase: UIView {
    private let contenu: NSTextStorage, lignes = NSLayoutManager(), zone: NSTextContainer
    private let mots: [NSRange]
    private let fins: [Int]     // jusqu'où effacer quand 1, 2, 3… mots sont dits : la virgule part avec son mot
    private var dits = 0

    private static let dit = UIColor.white.withAlphaComponent(0.36), aDire = UIColor.white

    init(_ texte: String, _ mots: [NSRange], taille: CGFloat, large: CGFloat) {
        let ligne = NSMutableParagraphStyle()
        ligne.lineSpacing = 4
        contenu = NSTextStorage(string: texte, attributes: [.font: UIFont.systemFont(ofSize: taille, weight: .bold), .foregroundColor: VuePhrase.aDire, .paragraphStyle: ligne])
        let place = NSTextContainer(size: CGSize(width: large, height: .greatestFiniteMagnitude))
        place.lineFragmentPadding = 0
        zone = place
        self.mots = mots
        fins = zip(mots, mots.dropFirst()).map { a, b in
            // Un guillemet ou une parenthèse qui s'ouvre appartient au mot d'après.
            let entre = NSRange(location: NSMaxRange(a), length: b.location - NSMaxRange(a))
            let ouvre = (texte as NSString).rangeOfCharacter(from: CharacterSet(charactersIn: "«“(["), options: [], range: entre)
            return ouvre.location == NSNotFound ? b.location : ouvre.location
        }
        super.init(frame: .zero)
        lignes.addTextContainer(zone)
        contenu.addLayoutManager(lignes)
        lignes.ensureLayout(for: zone)
        frame.size = CGSize(width: large, height: ceil(lignes.usedRect(for: zone).height))
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Les `n` premiers mots sont dits : ils s'effacent.
    func dire(_ n: Int) {
        let n = min(max(n, 0), mots.count)
        guard n != dits else { return }
        dits = n
        contenu.addAttribute(.foregroundColor, value: VuePhrase.aDire, range: NSRange(location: 0, length: contenu.length))
        contenu.addAttribute(.foregroundColor, value: VuePhrase.dit, range: NSRange(location: 0, length: n == 0 ? 0 : n == mots.count ? contenu.length : fins[n - 1]))
        setNeedsDisplay()
    }

    /// Le haut de la ligne du mot `n`.
    func ligne(_ n: Int) -> CGFloat {
        guard mots.indices.contains(n) else { return 0 }
        return lignes.lineFragmentRect(forGlyphAt: lignes.glyphIndexForCharacter(at: mots[n].location), effectiveRange: nil).minY
    }

    func mot(_ p: CGPoint) -> Int {
        let c = lignes.characterIndex(for: p, in: zone, fractionOfDistanceBetweenInsertionPoints: nil)
        return mots.firstIndex { NSMaxRange($0) > c } ?? max(0, mots.count - 1)
    }

    override func draw(_ r: CGRect) { lignes.drawGlyphs(forGlyphRange: lignes.glyphRange(for: zone), at: .zero) }

    /// Loin de l'écran, elle ne prend pas de mémoire.
    override var isHidden: Bool {
        didSet {
            guard isHidden != oldValue else { return }
            if isHidden { layer.contents = nil } else { setNeedsDisplay() }
        }
    }
}

struct TexteQuiSuit: UIViewRepresentable {
    let suivi: Suivi
    let taille: CGFloat
    let hauteur: CGFloat

    func makeUIView(context: Context) -> VueTexte {
        let v = suivi.vueNeuve()
        suivi.regler(taille: taille, hauteur: hauteur)
        return v
    }

    func updateUIView(_ v: VueTexte, context: Context) { suivi.regler(taille: taille, hauteur: hauteur) }
}
