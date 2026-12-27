import PaneCore
import XCTest

final class LoadingAnimationTests: XCTestCase {
    func testFirstPassFinishesBeforeTheCoverLeavesAndTheNextLoopRunsAtNormalSpeed() {
        for (columns, rows) in [(80, 25), (30, 2)] {
            for animation in LoadingAnimation.allCases {
                func picture(_ ms: Int) -> String {
                    animation.presentationFrame(at: .milliseconds(ms), columns: columns, rows: rows)
                }
                XCTAssertNotEqual(picture(150), picture(350))
                XCTAssertEqual(picture(350), picture(400))
                if animation != .light {
                    XCTAssertEqual(picture(350).trimmingCharacters(in: .whitespaces),
                                   LoadingAnimation.still(at: .milliseconds(400), columns: columns, rows: rows)
                                    .trimmingCharacters(in: .whitespaces))
                }
            }
        }
        XCTAssertEqual(LoadingAnimation.typed.presentationFrame(at: .milliseconds(1600), columns: 80, rows: 25),
                       LoadingAnimation.typed.presentationFrame(at: .zero, columns: 80, rows: 25))
    }

    func testTypingKeepsTheWholeFootprintFromTheFirstCellThroughTheNextLoop() {
        for ms in stride(from: 0, through: 3500, by: 50) {
            let time = Duration.milliseconds(ms)
            let logo = LoadingAnimation.typed.presentationFrame(at: time, columns: 34, rows: 13)
            XCTAssertEqual(logo.map(\.isWhitespace), LoadingAnimation.still(at: .zero).map(\.isWhitespace))
            for width in [1, 8, 24] {
                let line = LoadingAnimation.typed.presentationFrame(at: time, columns: width, rows: 2)
                XCTAssertEqual(line.count, min(width, 17))
            }
        }
    }

    func testFramesMatchTheThreeLogoFacetsInThePreview() {
        let middle: [LoadingAnimation: String] = [
            .typed: "   ▒▒▒▒▒▒░░░░░█    █░░░░░▒▒▒▒▒▒   ",
            .light: "   ░░░░░▒▒▒▓▓▓█    ▓░░░░░░░░░░░   ",
            .settling: "   ▒▒ ▒|{░░|░=     █░░░░░*▒+▒|▒   ",
        ]
        for animation in LoadingAnimation.allCases {
            let frame = animation.frame(at: .milliseconds(1050), columns: 34, rows: 13)
            let lines = frame.split(separator: "\n")
            XCTAssertEqual(lines.count, 13)
            XCTAssertTrue(lines.allSatisfy { $0.count == 34 })
            XCTAssertEqual(String(lines[6]), middle[animation])
        }
    }

    func testTypingStartsWithOneCursorAndSettlingEndsWithTheWholeLogo() {
        let first = LoadingAnimation.typed.frame(at: .zero, columns: 80, rows: 25)
        XCTAssertEqual(first.filter { !$0.isWhitespace }, "█")
        XCTAssertEqual(first, LoadingAnimation.typed.frame(at: .milliseconds(3200), columns: 80, rows: 25))
        let settled = LoadingAnimation.settling.frame(at: .seconds(2), columns: 80, rows: 25)
        XCTAssertEqual(settled, LoadingAnimation.still(at: .milliseconds(400)))
        XCTAssertEqual(settled.filter { !$0.isWhitespace }.count, 190)
    }

    func testOnlyTheCursorBlinksWithReduceMotion() {
        for columns in [1, 16, 34] {
            let on = LoadingAnimation.still(at: .zero, columns: columns, rows: 13)
            let off = LoadingAnimation.still(at: .milliseconds(400), columns: columns, rows: 13)
            XCTAssertEqual(on.last, "█")
            XCTAssertNotEqual(on, off)
            XCTAssertEqual(on.dropLast(), off.dropLast())
            XCTAssertEqual(on, LoadingAnimation.still(at: .milliseconds(800), columns: columns, rows: 13))
        }
    }

    func testTheOneLineVersionsMatchThePreview() {
        let frames = LoadingAnimation.allCases.map { $0.frame(at: .milliseconds(1050), columns: 33, rows: 13) }
        XCTAssertEqual(frames, ["reading the█", "░░░░░▒▓█▓▒ reading the pane", #"|e>din\ t0e p+_e"#])
    }

    func testANarrowOrShortPaneGetsOneLineThatFits() {
        for animation in LoadingAnimation.allCases {
            for (width, height) in [(33, 13), (34, 12), (4, 1)] {
                let frame = animation.frame(at: .seconds(2), columns: width, rows: height)
                XCTAssertFalse(frame.contains("\n"))
                XCTAssertLessThanOrEqual(frame.count, width)
                if width >= 33 { XCTAssertTrue(frame.contains("reading the pane")) }
            }
            XCTAssertEqual(animation.frame(at: .zero, columns: 0, rows: 5), "")
            XCTAssertEqual(animation.frame(at: .zero, columns: 34, rows: 0), "")
        }
    }
}
