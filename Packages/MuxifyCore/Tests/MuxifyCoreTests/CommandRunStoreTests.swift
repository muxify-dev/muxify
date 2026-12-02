import XCTest
@testable import MuxifyCore

final class CommandRunStoreTests: XCTestCase {
    private func paths() -> MuxifyPaths {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CommandRunStoreTests-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return MuxifyPaths(environment: ["XDG_STATE_HOME": root.path], home: "/nonexistent")
    }

    func testARunIsReadByAnotherStoreAndAnOlderRunChangesNothing() throws {
        let paths = paths()
        XCTAssertEqual(try CommandRunStore(paths: paths).times(), [:], "no state folder yet")
        let writer = CommandRunStore(paths: paths)
        try writer.add("unbench", at: Date(timeIntervalSince1970: 200))
        try writer.add("unbench", at: Date(timeIntervalSince1970: 100))
        try writer.add("pinTopic", at: Date(timeIntervalSince1970: 50))
        XCTAssertEqual(try CommandRunStore(paths: paths).times(),
                       ["unbench": Date(timeIntervalSince1970: 200), "pinTopic": Date(timeIntervalSince1970: 50)])
    }
}
