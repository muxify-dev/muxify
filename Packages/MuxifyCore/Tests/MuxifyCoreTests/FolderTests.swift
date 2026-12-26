import XCTest
@testable import MuxifyCore

final class FolderTests: XCTestCase {
    func testALocalFolderThatIsGoneComparesThroughItsNearestParent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/work", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: "work")
        let gone = Folder.local(root + "/link/removed/tree")
        XCTAssertEqual(gone.path, root + "/link/removed/tree", "the spelling stays as given")
        XCTAssertEqual(gone.real, String(cString: realpath(root + "/work", nil)) + "/removed/tree")
        XCTAssertTrue(Folder.local(root + "/link").contains(gone))
    }

    func testAnEmptyPathHoldsNoFolderAndNoFolderHoldsIt() {
        let empty = Folder.local("")
        XCTAssertFalse(empty.contains(Folder.local("/tmp")))
        XCTAssertFalse(Folder.local("/").contains(empty))
    }

    func testARemoteResolverMapsEitherSpellingThroughTheFoldersFoundThere() {
        let resolver = FolderResolver.known([Folder(path: "/h/Dev/app", real: "/h/real/app"), Folder(path: "/", real: "/")])
        let spellings = { (path: String) in [resolver.folder(path).path, resolver.folder(path).real] }
        XCTAssertEqual(spellings("/h/Dev/app/src/../lib"), ["/h/Dev/app/lib", "/h/real/app/lib"], "a Config spelling gets its real path")
        XCTAssertEqual(spellings("/h/real/app/lib"), ["/h/Dev/app/lib", "/h/real/app/lib"], "a real path gets its Config spelling")
        XCTAssertEqual(spellings("/srv/data"), ["/srv/data", "/srv/data"], "a folder under the root is not //srv/data")
    }

    /// The resolver and `FolderSet` look folders up by the parts of a path. Each must give what a look at every folder gives.
    func testTheIndexedLooksAgreeWithALookAtEveryFolder() {
        let parts = ["a", "ab", "b"]
        let one = parts.map { "/" + $0 }
        let paths = ["", "/", "rel", "rel/a"] + one + one.flatMap { above in parts.map { above + "/" + $0 } }
        // Real paths in another order than the shown ones, so shown and real spellings cross, and some folders share one.
        let folders = paths.indices.map { Folder(path: paths[$0], real: paths[($0 * 5 + 3) % paths.count]) }
        let asked = paths + paths.map { $0 + "/c" } + ["/abc", "/a/abc/d", "/c"]
        for step in 1...3 {
            for start in 0..<step {
                let known = Array(stride(from: start, to: folders.count, by: step).map { folders[$0] })
                let resolver = FolderResolver.known(known), set = FolderSet(known)
                for path in asked {
                    let found = resolver.folder(path), expected = Self.nearest(path, in: known)
                    XCTAssertEqual([found.path, found.real], [expected.path, expected.real], "\(path) in \(known)")
                    let folder = Folder(path: path, real: path)
                    XCTAssertEqual(set.holds(folder), known.contains { $0.contains(folder) }, "\(path) in \(known)")
                }
            }
        }
    }

    private static func nearest(_ path: String, in folders: [Folder]) -> Folder {
        let path = Folder.lexical(path)
        func moved(from holder: String, to other: String) -> String {
            let rest = path == holder ? "" : String(path.dropFirst(holder == "/" ? 1 : holder.count + 1))
            return rest.isEmpty || other == "/" ? other + rest : other + "/" + rest
        }
        func holds(_ holder: String) -> Bool { Folder(path: holder, real: holder).contains(Folder(path: path, real: path)) }
        let matches = folders.flatMap { known in
            (holds(known.path) ? [(known.path.count, Folder(path: path, real: moved(from: known.path, to: known.real)))] : [])
                + (holds(known.real) ? [(known.real.count, Folder(path: moved(from: known.real, to: known.path), real: path))] : [])
        }
        return matches.max { $0.0 < $1.0 }?.1 ?? Folder(path: path, real: path)
    }
}
