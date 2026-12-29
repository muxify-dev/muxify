import Foundation

/// The short mark of each Host, for a place with no room for its name: a cell of the Sidebar rail.
public enum HostLetters {
    /// At most two letters for each name (ADR 0157). A name of one word gives its first two characters, and a longer one
    /// the initials of its first two words: M2 gives M2, and Hetzner Workbench gives HW. Names that give the same letters
    /// keep the first one, and take as the second their first character that the others do not have at that place:
    /// Hetzner and Hetman give Hz and Hm.
    public static func letters(of hosts: [String]) -> [String: String] {
        // The order of the Config changes no letter. The name with the fewest letters to choose from goes first.
        let names = Set(hosts).map(Name.init).sorted { ($0.choices, $0.text) < ($1.choices, $1.text) }
        let groups = Dictionary(grouping: names) { $0.usual.lowercased() }
        var letters: [String: String] = [:]
        var taken: Set<String> = []
        for (usual, group) in groups where group.count == 1 {
            letters[group[0].text] = group[0].usual
            taken.insert(usual)
        }
        for name in names where letters[name.text] == nil {
            let rivals = groups[name.usual.lowercased(), default: []].filter { $0.text != name.text }
            let free = name.characters.indices.dropFirst().filter { index in
                name.characters[index].isPartOfWord && !taken.contains(name.mark(at: index).lowercased())
            }
            let own = free.first { index in
                rivals.allSatisfy { index >= $0.characters.count || $0.folded[index] != name.folded[index] }
            }
            let usual = taken.contains(name.usual.lowercased()) ? nil : name.usual
            let mark = own.map(name.mark) ?? usual ?? free.first.map(name.mark) ?? name.usual
            letters[name.text] = mark
            taken.insert(mark.lowercased())
        }
        return letters
    }

    private struct Name {
        let text: String
        /// The name from its first letter or digit. A name with none keeps all of it.
        let characters: [Character]
        /// `characters` without the difference between capitals and small letters, one element for each.
        let folded: [String]
        /// How many different second letters the name has.
        let choices: Int
        /// The letters that the name gives when no other name gives the same ones.
        let usual: String

        init(_ text: String) {
            self.text = text
            let trimmed = text.drop { !$0.isPartOfWord }
            characters = Array(trimmed.isEmpty ? text[...] : trimmed)
            folded = characters.map { $0.lowercased() }
            choices = Set(zip(characters, folded).dropFirst().filter { $0.0.isPartOfWord }.map(\.1)).count
            let words = trimmed.split { !$0.isPartOfWord }
            let second = words.count > 1 ? words[1].first?.capital : words.first?.dropFirst().first.map(String.init)
            usual = (characters.first?.capital ?? "") + (second ?? "")
        }

        func mark(at index: Int) -> String { characters[0].capital + String(characters[index]) }
    }
}

private extension Character {
    /// An apostrophe is part of its word: Anna's Mac has two words.
    var isPartOfWord: Bool { isLetter || isNumber || self == "'" || self == "\u{2019}" }
    /// One letter also for ß, which has the capital SS.
    var capital: String { String(uppercased().prefix(1)) }
}
