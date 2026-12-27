import XCTest
@testable import MuxifyCore

final class TabReplicaTests: XCTestCase {
    private let window = WindowID(rawValue: "@1")!, other = WindowID(rawValue: "@2")!
    private let a = WindowTab(id: UUID(), url: "https://a.test/"), b = WindowTab(id: UUID(), url: "https://b.test/")
    private let new = WindowTab(id: UUID(), url: "https://new.test/")

    private func replica(_ tabs: [WindowTab], revision: Int = 5) -> TabReplica {
        var replica = TabReplica()
        replica.read(["@1": WindowTabs(tabs, revision: revision), "@2": WindowTabs(revision: revision)])
        return replica
    }

    func testAnEditShowsAtOnceAndStaysOverAReadOfTheOlderList() throws {
        var replica = replica([a, b])
        replica.add(.close([a.id], entry: UUID()), to: window)
        XCTAssertEqual(replica.shown["@1"]?.tabs, [b])
        replica.read(["@1": WindowTabs([a, b, new], revision: 6)])
        XCTAssertEqual(replica.shown["@1"]?.tabs, [b, new], "another client's Tab comes, and the closed one stays closed")
        let sent = try XCTUnwrap(replica.next())
        replica.answer(sent.id, with: EditedTabs(windows: ["@1": WindowTabs([b, new], revision: 7)]))
        replica.read(["@1": WindowTabs([a, b, new], revision: 6)])
        XCTAssertEqual(replica.shown["@1"]?.tabs, [b, new], "a read that started before the write brought the Tab back")
        XCTAssertEqual(replica.pending, [])
    }

    func testAWholeListOfAnOlderMuxifyComesWithTheSameRevision() {
        var replica = replica([a, b])
        replica.read(["@1": WindowTabs([b], revision: 5)])
        XCTAssertEqual(replica.shown["@1"]?.tabs, [b])
    }

    func testEditsGoInOneBatchForEachWindowInTheirOrder() throws {
        var replica = replica([a, b])
        replica.add(.open([new], at: nil), to: window)
        replica.add(.close([a.id], entry: UUID()), to: window)
        XCTAssertEqual(replica.pending.map(\.edits.count), [2])
        let sent = try XCTUnwrap(replica.next())
        replica.add(.close([b.id], entry: UUID()), to: window)
        XCTAssertEqual(replica.pending.map(\.edits.count), [2, 1], "a batch that the server may have takes no more edits")
        XCTAssertEqual(replica.next(), sent, "the second send is the first one again")
        replica.add(.move([new.id], toWindow: other), to: window)
        XCTAssertEqual(replica.shown["@1"]?.tabs, [])
        XCTAssertEqual(replica.shown["@2"]?.tabs, [new])
        replica.refuse(sent.id)
        XCTAssertEqual(replica.shown["@1"]?.tabs, [a], "only the refused batch goes")
        XCTAssertEqual(replica.shown["@2"]?.tabs, [])
    }

    func testOnlyTheLastPageOfATabGoes() {
        var replica = replica([a, b])
        for step in 1...3 {
            replica.add(.navigate(a.id, url: "https://a.test/\(step)", title: "old"), to: window)
        }
        replica.add(.retitle(b.id, url: b.url, title: "B"), to: window)
        replica.add(.retitle(a.id, url: "https://a.test/3", title: "Three"), to: window)
        XCTAssertEqual(replica.pending.flatMap(\.edits), [.retitle(b.id, url: b.url, title: "B"),
                                                          .navigate(a.id, url: "https://a.test/3", title: "Three")])
    }

    func testAWindowThatNoReadListedYetTakesAnEdit() {
        var replica = TabReplica()
        replica.add(.open([new], at: nil), to: window)
        XCTAssertEqual(replica.shown["@1"]?.tabs, [new])
        replica.read(["@1": WindowTabs(), "@2": WindowTabs([b])])
        replica.keep(only: ["@1"])
        XCTAssertEqual(replica.shown.mapValues(\.tabs), ["@1": [new]])
    }
}
