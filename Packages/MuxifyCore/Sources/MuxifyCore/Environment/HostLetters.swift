import Foundation

/// The short mark of each Host, for a place with no room for its name: a cell of the Sidebar rail.
public enum HostLetters {
    /// The first letter of each name. Names with the same first letter also take their first character that no other
    /// one of them has at that place: Hetzner and Home give He and Ho, Hetzner 1 and Hetzner 2 give H1 and H2.
    public static func letters(of hosts: [String]) -> [String: String] {
        let names = Set(hosts).map { (name: $0, characters: Array($0.lowercased())) }
        var letters: [String: String] = [:]
        for host in names {
            let rivals = names.filter { $0.name != host.name && $0.characters.first == host.characters.first }.map(\.characters)
            let own = rivals.isEmpty ? nil : host.characters.indices.dropFirst().first { index in
                !host.characters[index].isWhitespace
                    && rivals.allSatisfy { index >= $0.count || $0[index] != host.characters[index] }
            }
            letters[host.name] = host.name.prefix(1).uppercased() + (own.map { String(host.characters[$0]) } ?? "")
        }
        return letters
    }
}
