import XCTest
@testable import MuxifyCore

/// Parent folders and new folders, on real folders: the discovery script and `NewSessionPath` run as the CLI and the
/// Host Server run them.
final class NewSessionPathTests: XCTestCase {
    private var home = ""

    override func setUpWithError() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-new-folder-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        home = String(cString: realpath(made.path, nil))
        addTeardownBlock { [home] in try? FileManager.default.removeItem(atPath: home) }
    }

    private func mkdirs(_ folders: [String]) throws {
        for folder in folders { try FileManager.default.createDirectory(atPath: "\(home)/\(folder)", withIntermediateDirectories: true) }
    }

    private func exists(_ folder: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: "\(home)/\(folder)", isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func relative(_ parents: [SessionPathParent]) -> [String] {
        parents.map { String($0.folder.path.dropFirst(home.count + 1)) + ($0.namePattern.map { " " + $0 } ?? "") }
    }

    private func parents(_ roots: [SessionPathRoot]) throws -> [SessionPathParent] {
        SessionPathDiscovery.parents(in: try XCTUnwrap(SessionPathDiscovery.output(for: roots)), roots: roots)
    }

    func testParentsFollowEachRootsRule() throws {
        try mkdirs(["dev/go", "dev/work/a", "dev/.hidden", "vaults/v1", "tree/a/b/c", "tree/.skip/x", "literal/x", "proj/x"])
        let roots = [SessionPathRoot(path: "\(home)/dev/*/*"), SessionPathRoot(path: "\(home)/vaults/*", displayDepth: 2),
                     SessionPathRoot(path: "\(home)/tree", depth: 3), SessionPathRoot(path: "\(home)/literal"),
                     SessionPathRoot(path: "\(home)/proj/proj-*"), SessionPathRoot(path: "\(home)/missing/*")]
        XCTAssertEqual(relative(try parents(roots)), [
            "dev/go *", "dev/work *", "vaults *", "tree", "tree/a", "tree/a/b", "proj proj-*",
        ], "a depth-0 glob gives the parents of its last part, a depth gives the root and the levels above it, a literal gives none")
    }

    func testAParentInsideARepositoryIsLeftOut() throws {
        try mkdirs(["code/repo/sub", "code/plain/sub"])
        _ = try CommandRunner().run(CommandInvocation(executable: "/usr/bin/env", arguments: ["git", "init", "-q", "\(home)/code/repo"]),
                                    environment: ["HOME": home, "PATH": "/usr/bin:/bin:/opt/homebrew/bin"])
        let roots = [SessionPathRoot(path: "\(home)/code", depth: 3)]
        XCTAssertEqual(relative(try parents(roots)), ["code", "code/plain", "code/plain/sub"], "a new folder in a repository is its subfolder")
    }

    func testMakeCreatesTheFolderAndNamesItByTheRootsDisplayDepth() throws {
        try mkdirs(["vaults/v1", "dev/work"])
        let roots = [SessionPathRoot(path: "\(home)/vaults/*", displayDepth: 2), SessionPathRoot(path: "\(home)/dev/*/*")]
        let cache = SessionPathCache(file: URL(fileURLWithPath: "\(home)/cache.json"))

        let made = try NewSessionPath.make(path: "\(home)/vaults/notes", roots: roots, aliases: [:], cache: cache)
        XCTAssertTrue(exists("vaults/notes"))
        XCTAssertEqual(made.name, "vaults/notes")
        XCTAssertEqual(made.folder.path, "\(home)/vaults/notes")
        XCTAssertEqual(cache.sessionPaths(of: configWith(roots)).sessionPaths.map(\.name).sorted(), ["vaults/notes", "vaults/v1"],
                       "the saved discovery already holds the new folder")

        XCTAssertEqual(try NewSessionPath.make(path: "\(home)/dev/work/slots", roots: roots, aliases: [:], cache: nil).name, "slots")
        XCTAssertEqual(try NewSessionPath.make(path: "\(home)/dev/work/slots", roots: roots, aliases: [:], cache: nil).name, "slots",
                       "an empty folder that is there already counts as made")
    }

    func testMakeRefusesWhatARootDoesNotMakeASessionPathOf() throws {
        try mkdirs(["dev/work", "dev/personal/taken", "proj/a", "full"])
        try Data("x".utf8).write(to: URL(fileURLWithPath: "\(home)/dev/work/file"))
        try mkdirs(["dev/work/full"])
        try Data("x".utf8).write(to: URL(fileURLWithPath: "\(home)/dev/work/full/file"))
        let roots = [SessionPathRoot(path: "\(home)/dev/*/*"), SessionPathRoot(path: "\(home)/proj/proj-*")]
        func refusal(_ path: String) -> NewFolderRefusal? {
            do { _ = try NewSessionPath.make(path: "\(home)/\(path)", roots: roots, aliases: [:], cache: nil) } catch { return error as? NewFolderRefusal }
            return nil
        }
        XCTAssertEqual(refusal("dev/work/full"), .notEmpty("\(home)/dev/work/full"))
        XCTAssertEqual(refusal("dev/work/file"), .notEmpty("\(home)/dev/work/file"))
        XCTAssertEqual(refusal("elsewhere/new"), .notAParent("\(home)/elsewhere/new"))
        XCTAssertEqual(refusal("dev/work/deep/er"), .notAParent("\(home)/dev/work/deep/er"))
        XCTAssertEqual(refusal("proj/slots"), .notMatching("proj-*"))
        XCTAssertEqual(refusal("dev/work/.cache"), .hidden)
        XCTAssertEqual(refusal("dev/work/taken"), .nameTaken(name: "taken", folder: Folder.local("\(home)/dev/personal/taken")))
        XCTAssertFalse(exists("proj/slots") || exists("dev/work/taken") || exists("dev/work/.cache"), "a refusal makes no folder")
    }

    func testNameChecksAloneNeedNoParent() {
        XCTAssertEqual(NewSessionPath.refusal(name: "  "), .empty)
        XCTAssertEqual(NewSessionPath.refusal(name: "a/b"), .nested)
        XCTAssertEqual(NewSessionPath.refusal(name: ".."), .hidden)
        XCTAssertNil(NewSessionPath.refusal(name: "my.app"))
        XCTAssertEqual(NewFolderRefusal.notMatching("proj-*").message, "Must match proj-*.")
    }

    private func configWith(_ roots: [SessionPathRoot]) -> Config {
        var config = Config()
        config.sessionRoots = roots
        return config
    }
}
