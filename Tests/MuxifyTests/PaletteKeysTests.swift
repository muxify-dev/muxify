import XCTest
@testable import MuxifyCore

final class PaletteKeysTests: XCTestCase {
    @MainActor func testBackspaceInTheEmptyFieldOfTheFirstStepKeepsThePaletteOpen() {
        let palette = CommandPalette()
        for config in [CommandPaletteConfig.goTo, .commands] {
            palette.toggle(config)
            palette.back()
            XCTAssertEqual(palette.current?.name, config.name, "⌫ closed \(config.name), and only ⎋ closes")
            palette.close()
        }
        palette.begin(.text(.renameTopic(TopicRecord(id: "t"))))
        palette.back()
        XCTAssertTrue(palette.isOpen, "⌫ closed an Action that opened at its first step")
        palette.close()
    }

    @MainActor func testBackspaceInTheEmptyFieldOfAnActionGoesBackToTheSearchThatStartedIt() {
        let palette = CommandPalette()
        palette.toggle(.commands)
        palette.query = "New Topic"
        palette.begin(.text(.renameTopic(TopicRecord(id: "t"))), keepingHistory: true)
        palette.back()
        XCTAssertEqual(palette.current?.name, CommandPaletteConfig.commands.name)
        XCTAssertEqual(palette.query, "New Topic")
        palette.close()
    }

    @MainActor func testEscapeHidesTheActionsMenuBeforeItClosesThePalette() {
        let palette = CommandPalette()
        palette.toggle(.commands)
        palette.showsActions = true
        palette.escape()
        XCTAssertFalse(palette.showsActions)
        XCTAssertTrue(palette.isOpen, "⎋ closed the palette while the actions menu showed")
        palette.escape()
        XCTAssertFalse(palette.isOpen, "⎋ with no menu did not close the palette")
    }

    @MainActor func testNewTopicFromCommandsGoesBackToTheSearchAndCloseAfterATitleMakesNoTopic() {
        let link = FakeEnvironmentLink()
        let store = store(on: link)
        store.palette.toggle(.commands)
        store.palette.query = "New Topic"
        store.palette.run(.newTopic)
        XCTAssertEqual(store.palette.breadcrumb?.contains("New Topic"), true, "the Command did not open its Text step")
        store.palette.back()
        XCTAssertEqual(store.palette.current?.name, CommandPaletteConfig.commands.name)
        XCTAssertEqual(store.palette.query, "New Topic", "⌫ did not give the Commands search back")
        store.palette.run(.newTopic)
        store.palette.query = "Do not create this"
        store.palette.close()
        XCTAssertEqual(link.requests, [], "Close made a Topic")
    }

}
