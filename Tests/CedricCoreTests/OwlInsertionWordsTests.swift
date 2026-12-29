import Foundation
import Testing
@testable import CedricCore

/// More ways to ask for an added line, each with one that must not count (cedric-use-19-l1), and YAML items with a tag
/// (cedric-use-16).
@Suite struct OwlInsertionWordsTests {
    @Test(arguments: ["Put a row after Pro for the Team plan.", "Include a row for Team.", "New row: Team, 49, 25, Chat", "One more row for Team, please.",
                      "Another bullet about parking", "And a new line at the end", "Put in two more items: milk and eggs",
                      "Füge eine Zeile für Team hinzu.", "Fügen Sie bitte einen neuen Eintrag für Team ein", "Ajoute une ligne pour Team après Pro",
                      "Insérer une nouvelle ligne", "Añade una fila para Team", "Agrega una nueva línea al final",
                      "Aggiungi una riga per Team", "Aggiungi un'altra voce"])
    func addsLines(request: String) { #expect(OwlInsertionIntent.isInsertion(request)) }

    @Test(arguments: ["Put the last row first.", "Put a comma after each row.", "Include the row totals in the summary.", "Is there another row for Team?",
                      "New row heights look wrong", "New rows are too long, shorten them", "Put a row in place of Pro instead",
                      "Ersetze die Zeile und füge eine Zeile hinzu", "Ajoute une virgule à la ligne 3", "Ajoute une ligne et supprime la dernière",
                      "Añade una coma en la fila 2", "Cambia una fila", "Aggiungi una virgola alla riga"])
    func changesLines(request: String) { #expect(!OwlInsertionIntent.isInsertion(request)) }

    @Test func aTagOrAnchorIsNotTheValue() {
        for (line, mapping) in [("- !!str \"a: b\"", false), ("- &x 'a: b'", false), ("- !!str a: b", true), ("- &base {a: 1}", true), ("- !!map &b key: 1", true), ("- !x y", false)] {
            #expect(OwlEditValidation.yamlItemIsMapping(line[...]) == mapping, "\(line)")
        }
        #expect(OwlEditValidation.yamlItemIsMapping("- &x") == nil)
    }
}
