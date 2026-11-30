import XCTest
@testable import MuxifyCore

/// Muxify and the bundled `muxify` find the Session Helper in their own app bundle (ADR 0108).
final class SessionHelperLookupTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("session-helper-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func file(_ path: String) throws -> String {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        return url.path
    }

    func testTheAppAndTheBundledCLIFindTheHelperInTheirBundle() throws {
        let helper = try file("My App.app/Contents/Helpers/Muxify Session Helper.app/Contents/MacOS/Muxify Session")
        let app = try file("My App.app/Contents/MacOS/MuxifyApp")
        let cli = try file("My App.app/Contents/Resources/bin/muxify")
        let link = root.appendingPathComponent("bin/muxify").path
        try FileManager.default.createDirectory(atPath: root.appendingPathComponent("bin").path, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: cli)

        let found = Folder.local(helper).real
        XCTAssertEqual(SessionHelper.executable(forProgramAt: app), found)
        XCTAssertEqual(SessionHelper.executable(forProgramAt: cli), found)
        XCTAssertEqual(SessionHelper.executable(forProgramAt: link), found, "a linked CLI runs tmux without the helper")
    }

    func testAProgramOutsideAnAppOrInAnAppWithoutTheHelperRunsTmuxDirectly() throws {
        XCTAssertNil(SessionHelper.executable(forProgramAt: try file("bin/muxify")))
        XCTAssertNil(SessionHelper.executable(forProgramAt: try file("Old.app/Contents/MacOS/MuxifyApp")))
    }
}
