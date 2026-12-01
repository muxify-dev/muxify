import XCTest
@testable import MuxifyCore

final class GrantWatchTests: XCTestCase {
    private func report(_ states: [Grant: GrantState]) -> GrantReport { GrantReport(states: states) }
    private let allAllowed = GrantReport(states: Dictionary(uniqueKeysWithValues: Grant.allCases.map { ($0, GrantState.allowed) }))
    private let current = GrantWatch(seenListVersion: GrantWatch.listVersion)

    func testParseReadsEachLineAndIgnoresTheRest() {
        let parsed = GrantReport.parse("local-network allowed\naccessibility missing\nfuture-grant missing\nfull-disk maybe\nnoise\n")
        XCTAssertEqual(parsed, report([.localNetwork: .allowed, .accessibility: .missing]))
    }

    func testLocalNetworkMissingNeedsAttention() {
        XCTAssertEqual(GrantWatch.attention(helper: report([.localNetwork: .missing]), muxify: report([:])), [.localNetwork])
    }

    func testAnOptionalGrantNeedsAttentionOnlyWhenMuxifyHasIt() {
        let helper = report([.accessibility: .missing, .fullDiskAccess: .missing])
        let muxify = report([.accessibility: .allowed, .fullDiskAccess: .missing])
        XCTAssertEqual(GrantWatch.attention(helper: helper, muxify: muxify), [.accessibility])
    }

    func testTheFirstLaunchOfANewerListOpensTheWindowOnce() {
        var watch = GrantWatch()
        XCTAssertTrue(watch.observe(helper: allAllowed, muxify: allAllowed))
        XCTAssertFalse(watch.observe(helper: allAllowed, muxify: allAllowed))
    }

    func testAGrantThatNewlyNeedsAttentionOpensTheWindowOnce() {
        var watch = current
        let missing = report([.localNetwork: .missing])
        XCTAssertTrue(watch.observe(helper: missing, muxify: allAllowed))
        XCTAssertFalse(watch.observe(helper: missing, muxify: allAllowed), "it opened again for the same grant")
    }

    func testALostGrantOpensTheWindowAgainAfterACheckSawItFine() {
        var watch = current
        let missing = report([.localNetwork: .missing])
        XCTAssertTrue(watch.observe(helper: missing, muxify: allAllowed))
        XCTAssertFalse(watch.observe(helper: allAllowed, muxify: allAllowed))
        XCTAssertTrue(watch.observe(helper: missing, muxify: allAllowed))
    }

    func testAnotherGrantOpensTheWindowWhileTheFirstStaysMissing() {
        var watch = current
        XCTAssertTrue(watch.observe(helper: report([.localNetwork: .missing]), muxify: allAllowed))
        XCTAssertTrue(watch.observe(helper: report([.localNetwork: .missing, .accessibility: .missing]), muxify: allAllowed))
    }

    func testTheMemoryKeepsAcrossLaunches() throws {
        let suite = "GrantWatchTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var watch = GrantWatch(defaults: defaults)
        XCTAssertEqual(watch, GrantWatch())
        _ = watch.observe(helper: report([.localNetwork: .missing]), muxify: allAllowed)
        watch.save(to: defaults)
        XCTAssertEqual(GrantWatch(defaults: defaults), watch)
    }
}
