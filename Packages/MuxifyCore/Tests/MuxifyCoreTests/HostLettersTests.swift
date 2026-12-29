import XCTest
@testable import MuxifyCore

final class HostLettersTests: XCTestCase {
    func testAHostHasTwoLettersOfItsNameAndHostsThatShareThemTakeTheirFirstOwnCharacter() {
        let cases: [([String], [String: String])] = [
            ([], [:]),
            // One word gives its first two characters, more words their initials.
            (["M2", "Hetzner Workbench"], ["M2": "M2", "Hetzner Workbench": "HW"]),
            (["home", "MBP", "x"], ["home": "Ho", "MBP": "MB", "x": "X"]),
            (["hetzner-workbench", "Big Mac Studio"], ["hetzner-workbench": "HW", "Big Mac Studio": "BM"]),
            (["Hetzner 1", "Hetzner 2"], ["Hetzner 1": "H1", "Hetzner 2": "H2"]),
            (["Home", "Home 2"], ["Home": "Ho", "Home 2": "H2"]),
            (["Anna's Mac", "Ben\u{2019}s MacBook"], ["Anna's Mac": "AM", "Ben\u{2019}s MacBook": "BM"]),
            // A sign before the name does not count.
            (["🏠 home", "home"], ["🏠 home": "Hm", "home": "Ho"]),
            (["🏠"], ["🏠": "🏠"]),
            // The same letters: the first character that is different.
            (["Hetzner", "Hetman"], ["Hetzner": "Hz", "Hetman": "Hm"]),
            (["Hetzner Workbench", "Home Works"], ["Hetzner Workbench": "He", "Home Works": "Ho"]),
            (["Home", "Homes"], ["Home": "Ho", "Homes": "Hs"]),
            (["prod-1", "prod-2", "prod-10"], ["prod-1": "P1", "prod-2": "P2", "prod-10": "P0"]),
            // A new second letter is not one that another Host has already.
            (["Hetzner Workbench", "Home Works", "Hera"], ["Hetzner Workbench": "Ht", "Home Works": "Ho", "Hera": "He"]),
            // The name with fewer letters to choose from goes first.
            (["x1a", "X (1)"], ["x1a": "Xa", "X (1)": "X1"]),
        ]
        for (hosts, letters) in cases {
            XCTAssertEqual(HostLetters.letters(of: hosts), letters)
            XCTAssertEqual(HostLetters.letters(of: hosts.reversed()), letters, "the order changes the letters")
        }
    }
}
