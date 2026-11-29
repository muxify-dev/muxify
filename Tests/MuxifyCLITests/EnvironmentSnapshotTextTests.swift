import XCTest
@testable import MuxifyCLI
import MuxifyCore

final class EnvironmentSnapshotTextTests: XCTestCase {
    func testTheTextFormHasTheCardsAboveTheBenchLineARowForTheLineAndTheCardsBelowAndNamesTheSessions() throws {
        let json = #"""
        {"tags":[],
         "sessions":[{"id":"$1","name":"game/fix","activity":10,"mark":"blocked","topic":"a","windows":[]},
                     {"id":"$2","name":"notes","activity":20,"mark":null,"topic":null,"windows":[]},
                     {"id":"$3","name":"tools","activity":30,"mark":"working","topic":null,"windows":[]}],
         "pinned":[{"kind":"topic","mark":null,"sessions":[],
                    "topic":{"id":"p","label":"Pinned","note":null,"tags":[],"state":"dormant"}}],
         "unpinned":{"kind":"bench_line",
                     "above":[{"kind":"topic","mark":"blocked","sessions":["$1"],
                               "topic":{"id":"a","label":"Fix\tit","note":"why","tags":["backend","release"],"state":"live"}},
                              {"kind":"session","mark":"working","sessions":["$3"]},
                              {"kind":"dormant_session","id":"board-1","name":"chores","sessions":[]}],
                     "below":[{"kind":"topic","mark":"unread","sessions":[],
                               "topic":{"id":"b","label":"Untitled 1","note":null,"tags":[],"state":"empty"}}]},
         "no_topic":["$2"]}
        """#
        let snapshot = try JSONDecoder().decode(EnvironmentSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.text, """
            Sessions
            $1\tgame/fix\tblocked\tFix it
            $2\tnotes\t\t
            $3\ttools\tworking\t
            Pinned
            topic\tp\tPinned\tdormant\t\t\t
            Above the Bench line
            topic\ta\tFix it\tlive\tblocked\t#backend #release\tgame/fix
            session\t$3\ttools\tworking
            dormant session\tboard-1\tchores
            Bench line
            Below the Bench line
            topic\tb\tUntitled 1\tempty\tunread\t\t
            No Topic
            $2\tnotes

            """)
        XCTAssertFalse(snapshot.text.contains("In Play") || snapshot.text.contains("open place"))
    }

    func testTheBenchLineRowPrintsWithNoCardOnEitherSideAndOtherEmptySectionsDoNot() throws {
        let json = #"""
        {"tags":[],"sessions":[],"pinned":[],"no_topic":[],
         "unpinned":{"kind":"bench_line","above":[],"below":[]}}
        """#
        let snapshot = try JSONDecoder().decode(EnvironmentSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.text, "Bench line\n")
    }

    func testASnapshotOfTheInPlayFormPrintsAsTheBenchLineForm() throws {
        let json = #"""
        {"tags":[],"sessions":[],"pinned":[],"no_topic":[],
         "unpinned":{"kind":"in_play","limit":1,"guests":[],
                     "places":[{"kind":"topic","mark":null,"sessions":[],
                                "topic":{"id":"a","label":"Fix","note":null,"tags":[],"state":"empty"}}],
                     "bench":[{"kind":"topic","mark":null,"sessions":[],
                               "topic":{"id":"b","label":"Next","note":null,"tags":[],"state":"empty"}}]}}
        """#
        let snapshot = try JSONDecoder().decode(EnvironmentSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.text, "Above the Bench line\ntopic\ta\tFix\tempty\t\t\t\nBench line\nBelow the Bench line\ntopic\tb\tNext\tempty\t\t\t\n")
    }
}
