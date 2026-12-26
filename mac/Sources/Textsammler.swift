import Foundation

/// Sammelt den Text einer Erkennung. Apples Offline-Erkennung fängt nach einer Sprechpause
/// wieder bei null an und liefert am Ende nur den letzten Abschnitt. Deshalb wird jeder
/// Abschnitt gemerkt, sobald ein neuer beginnt.
struct Textsammler {
    private var fertig: [String] = []
    private var aktuell = ""
    private var abgeschlossen = false

    var text: String { (fertig + [aktuell]).filter { !$0.isEmpty }.joined(separator: " ") }

    /// `abschnittEnde`: Apple meldet zu diesem Ergebnis, dass der Abschnitt zu Ende ist.
    mutating func neu(_ roh: String, abschnittEnde: Bool) {
        let t = roh.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { if abschnittEnde { abgeschlossen = true }; return }
        if !aktuell.isEmpty && faengtNeuAn(t) { fertig.append(aktuell) }
        aktuell = t
        abgeschlossen = abschnittEnde
    }

    private func faengtNeuAn(_ t: String) -> Bool {
        let alt = Textsammler.woerter(aktuell), neu = Textsammler.woerter(t)
        guard !alt.isEmpty, !neu.isEmpty else { return false }
        // Wie viele der ersten Wörter stimmen überein? Eine Korrektur behält den Anfang meist bei.
        let n = min(alt.count, neu.count, 6)
        let gleich = (0..<n).filter { alt[$0] == neu[$0] }.count
        if gleich * 2 >= n { return false }
        // Nach einem gemeldeten Ende ist ein anderer Anfang ein neuer Abschnitt,
        // sonst nur, wenn der Text dabei deutlich kürzer geworden ist.
        return abgeschlossen || neu.count * 2 <= alt.count
    }

    private static func woerter(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
}
