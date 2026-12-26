import Foundation
// Lädt das Modell wie die App und wandelt die deutsche Testaufnahme aus dem Modellpaket um.
if !Modell.vorhanden {
    let e = Modell().laden(abbruch: { false }, fortschritt: { _ in }, entpacken: { print("entpacke") })
    guard case .ok = e else { print("Laden: \(e)"); exit(1) }
}
guard let g = Gespraech(ordner: Modell.ordner, vadDatei: URL(fileURLWithPath: CommandLine.arguments[1])) else { print("Start fehlgeschlagen"); exit(1) }
let datei = CommandLine.arguments.count > 2 ? URL(fileURLWithPath: CommandLine.arguments[2])
    : Modell.ordner.appendingPathComponent("test_wavs/de.wav")
for lauf in 1...2 {
    var t: [String] = [], p = 0.0
    let e = g.umwandeln(datei, lang: "de-DE", abbruch: { false }, text: { t.append($0) }, fortschritt: { p = $0 })
    print(lauf, e, p, t.joined(separator: " "))
    guard case .ok(let n) = e, n > 0, p == 1, t.joined().count > 15 else { exit(1) }
}
