import SwiftUI
import UIKit

/// Le texte qui défile tout seul pendant qu'il parle ; à l'arrêt, il le fait défiler au doigt et la prise suivante part de là.
final class Prompteur: ObservableObject {
    weak var vue: UITextView?
    private var lien: CADisplayLink?
    var vitesse: Double = 3

    var position: Double { Double(vue?.contentOffset.y ?? 0) }

    func aller(_ y: Double) {
        guard let v = vue else { return }
        v.setContentOffset(CGPoint(x: 0, y: max(0, y)), animated: true)
    }

    func defiler(_ oui: Bool) {
        lien?.invalidate(); lien = nil
        guard oui else { return }
        let l = CADisplayLink(target: self, selector: #selector(pas))
        l.add(to: .main, forMode: .common)
        lien = l
    }

    @objc private func pas() {
        guard let v = vue else { return }
        let max = Swift.max(0, v.contentSize.height - v.bounds.height)
        let y = Swift.min(max, v.contentOffset.y + CGFloat(vitesse * 0.35))
        v.contentOffset = CGPoint(x: 0, y: y)
    }
}

struct TextePrompteur: UIViewRepresentable {
    let texte: String
    let prompteur: Prompteur

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = false
        v.backgroundColor = .clear
        v.showsVerticalScrollIndicator = false
        v.textContainerInset = UIEdgeInsets(top: 24, left: 22, bottom: 0, right: 22)
        v.attributedText = TextePrompteur.mettreEnForme(texte)
        // Du blanc en bas pour pouvoir lire la dernière ligne en haut de l'écran.
        v.contentInset.bottom = UIScreen.main.bounds.height * 0.6
        prompteur.vue = v
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) { prompteur.vue = v }

    static func mettreEnForme(_ texte: String) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 10
        p.paragraphSpacing = 22
        let lignes = texte.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return NSAttributedString(string: lignes.joined(separator: "\n"), attributes: [
            .font: UIFont.systemFont(ofSize: 30, weight: .bold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: p,
        ])
    }
}
