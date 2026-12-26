import Foundation
func pruefe(_ name: String, _ folge: [(String, Bool)], _ soll: String) {
    var s = Textsammler()
    for (t, e) in folge { s.neu(t, abschnittEnde: e) }
    guard s.text == soll else { print("FEHLER \(name): \(s.text)"); exit(1) }
    print("ok \(name)")
}
pruefe("Neustart nach Pause", [("Guten", false), ("Guten Tag zusammen", true), ("Wie", false), ("Wie geht es", true)], "Guten Tag zusammen Wie geht es")
pruefe("Neustart ohne Meldung", [("Das ist ein langer Satz", false), ("Und", false), ("Und weiter", false)], "Das ist ein langer Satz Und weiter")
pruefe("Fortlaufend", [("Hallo", false), ("Hallo Welt", true), ("Hallo Welt und mehr", false), ("Hallo, Welt und mehr.", true)], "Hallo, Welt und mehr.")
pruefe("Korrektur", [("Als", false), ("Also gut", false), ("Also gut dann", true)], "Also gut dann")
pruefe("Leeres Ende", [("Hallo Welt", true), ("", true)], "Hallo Welt")
pruefe("Endergebnis wiederholt", [("Eins zwei drei", true), ("Eins zwei drei.", true)], "Eins zwei drei.")
