import XCTest
@testable import MuxifyCore

final class HostLettersTests: XCTestCase {
    func testAHostHasItsFirstLetterAndHostsThatShareItAddTheirFirstOwnCharacter() {
        let cases: [([String], [String: String])] = [
            ([], [:]),
            (["M5", "Hetzner Workbench"], ["M5": "M", "Hetzner Workbench": "H"]),
            (["Hetzner Workbench", "Home"], ["Hetzner Workbench": "He", "Home": "Ho"]),
            (["Hetzner 1", "Hetzner 2"], ["Hetzner 1": "H1", "Hetzner 2": "H2"]),
            (["M5", "M2", "Hetzner"], ["M5": "M5", "M2": "M2", "Hetzner": "H"]),
            (["home", "Hetzner"], ["home": "Ho", "Hetzner": "He"]),
            (["Home", "Home 2"], ["Home": "H", "Home 2": "H2"]),
        ]
        for (hosts, letters) in cases {
            XCTAssertEqual(HostLetters.letters(of: hosts), letters)
        }
    }
}
