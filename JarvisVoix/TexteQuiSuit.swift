import SwiftUI
import UIKit

/// Le texte à dire, et l'endroit où il en est. Ce qu'il a dit s'efface, la ligne qu'il lit reste en haut, collée sous l'objectif :
/// ses yeux ne bougent presque pas. Son doigt garde toujours la main.
@MainActor
final class Suivi: NSObject, ObservableObject, UITextViewDelegate {
    /// Le dernier mot dit (-1 = rien encore).
    @Published private(set) var mot = -1
    private(set) var phrases: [String] = []

    private var fil = Fil([])
    private var plages: [NSRange] = []      // chaque mot, à sa place dans le texte affiché
    private var phraseDe: [Int] = []        // et sa phrase
    private var vus: Set<Int> = []          // les mots entendus pendant cette prise
    private var texte = NSAttributedString()
    private weak var vue: UITextView?
    private var reserve: NSTextStorage?     // le texte affiché (la vue ne le garde pas toute seule)
    private var taille: CGFloat = 30, hauteur: CGFloat = 0
    private var doigt = false
    private var reste = 0.0
    /// Il lit toujours un peu en avance sur ce que l'iPhone vient d'entendre.
    private let avance = 2

    private static let dit = UIColor.white.withAlphaComponent(0.36), aDire = UIColor.white

    // MARK: le texte

    func poser(_ p: [String]) {
        phrases = p
        let tout = p.joined(separator: "\n")
        plages = []
        phraseDe = []
        var mots: [String] = [], debut = 0
        for (i, x) in p.enumerated() {
            for m in Mots.places(x) {
                mots.append(m.mot)
                plages.append(NSRange(location: debut + m.plage.location, length: m.plage.length))
                phraseDe.append(i)
            }
            debut += x.utf16.count + 1
        }
        fil = Fil(mots)
        mot = -1
        vus = []
        ecrire(tout)
    }

    private func ecrire(_ tout: String) {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4
        p.paragraphSpacing = taille * 0.45
        texte = NSAttributedString(string: tout, attributes: [
            .font: UIFont.systemFont(ofSize: taille, weight: .bold), .foregroundColor: Suivi.aDire, .paragraphStyle: p,
        ])
        remettre()
    }

    /// Le texte, ce qui est déjà dit, et la bonne ligne en haut. Aussi quand l'écran change de forme.
    private func remettre() {
        guard let v = vue else { return }
        v.attributedText = texte
        v.contentInset.bottom = max(0, hauteur - taille * 2.6) // la dernière phrase monte elle aussi jusqu'en haut
        colorier(de: -1, a: mot)
        defiler(anime: false)
    }

    func vueNeuve() -> UITextView {
        let zone = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        zone.widthTracksTextView = true
        let lignes = NSLayoutManager(), contenu = NSTextStorage()
        lignes.addTextContainer(zone)
        contenu.addLayoutManager(lignes)
        reserve = contenu
        let v = VueTexte(frame: .zero, textContainer: zone)
        v.neuve = { [weak self] in self?.remettre() }
        v.isEditable = false
        v.isSelectable = false
        v.backgroundColor = .clear
        v.showsVerticalScrollIndicator = false
        v.contentInsetAdjustmentBehavior = .never
        v.textContainerInset = UIEdgeInsets(top: 10, left: 14, bottom: 0, right: 14)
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
        ecrire(phrases.joined(separator: "\n"))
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
    var fini: Bool { !plages.isEmpty && mot >= plages.count - 2 }

    /// Les phrases dites pendant cette prise : plus de la moitié de leurs mots a été entendue.
    var dites: Set<Int> {
        var n: [Int: Int] = [:], tous: [Int: Int] = [:]
        for (i, p) in phraseDe.enumerated() { tous[p, default: 0] += 1; if vus.contains(i) { n[p, default: 0] += 1 } }
        return Set(n.filter { Double($0.value) >= Double(tous[$0.key] ?? 1) * 0.55 }.keys)
    }

    /// Ses mots un peu rares, pour aider la dictée (100 au plus).
    var aide: [String] {
        var deja: Set<String> = []
        let mots = phrases.joined(separator: " ").components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 5 }
        return Array(mots.filter { deja.insert($0.lowercased()).inserted }.sorted { ($0.first?.isUppercase ?? false) && !($1.first?.isUppercase ?? false) }.prefix(100))
    }

    private func placer(_ i: Int) {
        let avant = mot
        mot = i
        colorier(de: avant, a: i)
        defiler(anime: true)
    }

    private func colorier(de a: Int, a b: Int) {
        guard let s = vue?.textStorage, a != b else { return }
        let bas = max(0, min(a, b) + 1), haut = min(max(a, b), plages.count - 1)
        guard bas <= haut, NSMaxRange(plages[haut]) <= s.length else { return }
        s.addAttribute(.foregroundColor, value: b > a ? Suivi.dit : Suivi.aDire, range: NSUnionRange(plages[bas], plages[haut]))
    }

    /// La ligne à lire se pose juste sous celle qu'il vient de dire, en haut du cadre.
    private func defiler(anime: Bool) {
        guard let v = vue, !plages.isEmpty, !doigt, v.textStorage.length > 0, v.bounds.width > 50 else { return }
        let i = min(max(mot + 1 + (mot >= 0 ? avance : 0), 0), plages.count - 1)
        let r = v.layoutManager.lineFragmentRect(forGlyphAt: v.layoutManager.glyphIndexForCharacter(at: plages[i].location), effectiveRange: nil)
        let y = max(0, r.minY + v.textContainerInset.top - taille * 1.35)
        guard abs(y - v.contentOffset.y) > 3 else { return }
        let bouger = { v.contentOffset = CGPoint(x: 0, y: y) }
        if anime { UIView.animate(withDuration: 0.4, delay: 0, options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState], animations: bouger) } else { bouger() }
    }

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
        let avant = mot
        fil.aller(i - 1)
        mot = fil.ou
        colorier(de: avant, a: mot)
    }

    private func motA(_ p: CGPoint) -> Int? {
        guard let v = vue, !plages.isEmpty else { return nil }
        let dedans = CGPoint(x: p.x - v.textContainerInset.left, y: p.y - v.textContainerInset.top)
        let c = v.layoutManager.characterIndex(for: dedans, in: v.textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        return plages.firstIndex { NSMaxRange($0) > c } ?? plages.count - 1
    }
}

/// Un texte qui prévient quand sa largeur change (iPhone tourné, écran qui s'ouvre).
private final class VueTexte: UITextView {
    var neuve: () -> Void = {}
    private var large: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width != large else { return }
        large = bounds.width
        neuve()
    }
}

struct TexteQuiSuit: UIViewRepresentable {
    let suivi: Suivi
    let taille: CGFloat
    let hauteur: CGFloat

    func makeUIView(context: Context) -> UITextView {
        let v = suivi.vueNeuve()
        suivi.regler(taille: taille, hauteur: hauteur)
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) { suivi.regler(taille: taille, hauteur: hauteur) }
}
