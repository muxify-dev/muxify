import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class PaletteTagsTests: XCTestCase {
    private func tag(_ name: String) -> Tag { Tag(name: name)! }
    private func defined(_ name: String) -> SearchField { .tag(TagDefinition(tag: tag(name))) }

    func testAHashWordMatchesOnlyTagsAndAnotherWordNeverMatchesATag() throws {
        let fields: [SearchField] = [.title("Fix reward drop"), .typeWord("topic"), defined("backend"), defined("release")]
        let hash = try XCTUnwrap(FieldsMatch.best(FuzzyQuery("#ba"), in: fields))
        XCTAssertEqual(hash.positions, [2: [0, 1, 2]])
        XCTAssertNil(FieldsMatch.best(FuzzyQuery("#fix"), in: fields), "# does not match words in the title")
        XCTAssertNil(FieldsMatch.best(FuzzyQuery("backend"), in: fields), "a word without # does not match a Tag")
        XCTAssertNil(FieldsMatch.best(FuzzyQuery("#ba"), in: [.title("#backend notes")]))
        let tagged = FuzzyRanker.list([PickSectionInput(id: "s", rule: .ranked(showsWhenEmpty: true), candidates: [
            PickCandidate(id: "t", kind: .topic, title: "Fix reward drop", fields: [defined("backend")], pick: .available("t")),
            PickCandidate(id: "u", kind: .topic, title: "Docs pass", pick: .available("u")),
            PickCandidate(id: "tag", kind: .tag, title: "#backend", pick: .available("tag"), titlePlace: .tag),
        ])], query: FuzzyQuery("#ba"), rules: .standard)
        XCTAssertEqual(tagged.rows.map(\.id), ["tag", "t"], "on a tie the shorter title goes first")
        XCTAssertEqual(tagged.rows[1].tags.map(\.text), [Highlighted(text: "#backend", marks: [0, 1, 2])], "the matched Tag shows after the title")
        XCTAssertEqual(tagged.rows[1].detail.text, "", "a Tag is not in the detail line")
        XCTAssertEqual(tagged.rows[0].title, Highlighted(text: "#backend", marks: [0, 1, 2]))
        XCTAssertEqual(tagged.rows[0].tags, [], "a Tag row's title is not repeated as a chip")
        let unmatched = FuzzyRanker.list([PickSectionInput(id: "s", rule: .ranked(showsWhenEmpty: true), candidates: [
            PickCandidate(id: "t", kind: .topic, title: "Fix reward drop", fields: [defined("backend"), defined("release")], pick: .available("t")),
        ])], query: FuzzyQuery(""), rules: .standard)
        XCTAssertEqual(unmatched.rows[0].tags.map(\.text), [.plain("#backend"), .plain("#release")], "a Topic's Tags show with no query")
    }

    private let defined = ConfigTags(["release", "backend", "ops", "qa"].map { TagDefinition(tag: Tag(name: $0)!) })

    func testNewTopicTextKeepsTagWordsOutOfTheTitleAndRefusesAHashWordThatNoTagMatches() {
        let field = TagField(mode: .newTopic, defined: defined, chips: [tag("release")])
        let text = field.text("Fix #Backend reward #1 drop # #re")
        XCTAssertEqual(text.draft, "#re")
        XCTAssertEqual(text.title, "Fix reward drop #", "a lone # is title text")
        XCTAssertEqual(text.tags, [tag("release"), tag("backend")])
        XCTAssertEqual(text.refusedWords, ["#1", "#re"], "↩ does nothing while a # word names no Tag of the Config")
        XCTAssertEqual(text.withoutDraft, "Fix #Backend reward #1 drop # ")
        XCTAssertNil(field.text("Fix #re ").draft, "a space after the word ends the draft")
        XCTAssertNil(field.text("Fix drop").draft)
        XCTAssertEqual(field.text("Fix #").draft, "#", "a lone # shows every Tag")
        XCTAssertEqual(field.text("#backend").title, "")
    }

    func testWithTagsOffHashIsPlainTitleText() {
        let field = TagField(mode: .newTopic, defined: nil)
        let text = field.text("Fix #123 in #backend")
        XCTAssertEqual(text.title, "Fix #123 in #backend")
        XCTAssertEqual(text.tags, [])
        XCTAssertEqual(text.refusedWords, [])
        XCTAssertNil(field.text("Fix #").draft, "no Tag rows while Tags are off")
    }

    func testEditTagsTextTakesWordsWithoutHashAndRefusesTheWordsThatAreNotConfigTags() {
        let field = TagField(mode: .editTags(TopicRecord(id: "t")), defined: defined, chips: [tag("ops")])
        let text = field.text("release #ops ba")
        XCTAssertEqual(text.draft, "#ba")
        XCTAssertEqual(text.tags, [tag("ops"), tag("release")])
        XCTAssertEqual(text.withoutDraft, "release #ops ")
        XCTAssertEqual(field.text("qa a_b #c.d bazel").refusedWords, ["a_b", "#c.d", "bazel"])
        XCTAssertEqual(TagField(mode: .editTags(TopicRecord(id: "t")), defined: defined).text("").tags, [])
    }

    @MainActor
    func testASpaceAfterAWordThatNamesAConfigTagMakesAChipThatBackspaceRemovesWhole() {
        let space = KeyTrigger(modifiers: [], key: .character(" "))
        let palette = CommandPalette()
        palette.begin(.text(.tags(TagField(mode: .newTopic, defined: defined))), text: "Fix #Backend")
        XCTAssertTrue(palette.handleFlow(space))
        XCTAssertEqual(palette.flow?.tagField?.chipField.chips, [tag("backend")])
        XCTAssertEqual(palette.query, "Fix ", "the chip takes the Tag word out of the field")
        for typed in ["Fix #back", "Fix #a.b", "Fix #bazel", "Fix #", "Fix ", "Fix drop"] {
            palette.query = typed
            XCTAssertFalse(palette.handleFlow(space), "\(typed): the space goes into the field")
            XCTAssertEqual(palette.flow?.tagField?.chipField.chips, [tag("backend")], typed)
        }

        palette.begin(.text(.tags(TagField(mode: .editTags(TopicRecord(id: "t")), defined: defined, chips: [tag("ops")]))), text: "QA")
        XCTAssertTrue(palette.handleFlow(space), "Edit Tags takes a word without #")
        XCTAssertEqual(palette.flow?.tagField?.chipField.chips, [tag("ops"), tag("qa")])
        XCTAssertEqual(palette.query, "")
        palette.back()
        XCTAssertEqual(palette.flow?.tagField?.chipField.chips, [tag("ops")], "⌫ in the empty field removes the new chip whole")
    }

    @MainActor
    func testNewTopicDoesNothingOnReturnUntilTheTitleHasText() {
        let store = WorkspaceStore(configStore: ConfigStore(path: FileManager.default.temporaryDirectory
            .appendingPathComponent("muxify-new-topic-\(UUID().uuidString).yaml").path), defaults: isolatedDefaults(), visitStore: isolatedVisits())
        let palette = store.palette
        palette.begin(.text(.tags(TagField(mode: .newTopic, defined: defined, chips: [tag("backend")]))))
        for typed in ["", "   ", " #backend "] {
            palette.query = typed
            XCTAssertFalse(palette.canAccept, "\"\(typed)\" has no title")
            XCTAssertEqual(palette.stepNote, "Give the Topic a title.")
            palette.accept(.accept)
            XCTAssertFalse(store.changingTopic, "\"\(typed)\": ↩ makes no Topic, not even an Untitled one")
        }
        palette.query = "Fix drop"
        XCTAssertTrue(palette.canAccept)
        XCTAssertNotEqual(palette.stepNote, "Give the Topic a title.")

        palette.begin(.text(.tags(TagField(mode: .editTags(TopicRecord(id: "t")), defined: defined))))
        palette.query = ""
        XCTAssertTrue(palette.canAccept, "Edit Tags may save no Tags")
    }

    func testATopicRowShowsItsConfigTagsAsChipsInTheirConfigColour() throws {
        let pair = MarkColor.pair(light: .rgb(red: 0x5e, green: 0x8c, blue: 0x6a), dark: .rgb(red: 0x7f, green: 0xa8, blue: 0x8a))
        let shown = [ShownTag(tag: tag("be"), definition: TagDefinition(tag: tag("be"), color: pair)),
                     ShownTag(tag: tag("ops"), definition: TagDefinition(tag: tag("ops"), color: .single(.system(.teal)))),
                     ShownTag(tag: tag("old"), definition: nil)]
        let rows = { (query: String) in
            FuzzyRanker.list([PickSectionInput(id: "s", rule: .ranked(showsWhenEmpty: true), candidates: [
                PickCandidate(id: "topic", kind: .topic, title: "Fix drop", fields: SearchField.tags(shown), pick: .available("topic")),
            ])], query: FuzzyQuery(query), rules: .standard).rows
        }
        XCTAssertEqual(rows("#be").map(\.id), ["topic"], "the name finds the Tag")
        XCTAssertEqual(rows("").first?.tags, [RowTag(text: .plain("#be"), color: pair), RowTag(text: .plain("#ops"), color: .single(.system(.teal)))],
                       "each chip shows the name in the Tag's Config colour, and not a Tag the Config no longer defines")
        XCTAssertEqual(rows("#old").map(\.id), [], "a Tag the Config no longer defines is not searched")
    }

    @MainActor
    func testTheTagChipsOfNewTopicAndEditTagsHaveTheirConfigColour() {
        let colored = ConfigTags([TagDefinition(tag: tag("work"), color: .pair(light: .system(.blue), dark: .rgb(red: 1, green: 2, blue: 3))),
                                  TagDefinition(tag: tag("ops"), color: .single(.system(.red)))])
        let palette = CommandPalette()
        palette.begin(.text(.tags(TagField(mode: .newTopic, defined: colored, chips: [tag("ops"), tag("work")]))))
        XCTAssertEqual(palette.fieldChips.map(\.title), ["#ops", "#work"], "a chip shows the Tag's name")
        XCTAssertEqual(palette.fieldChips.map(\.color), [.single(.system(.red)), .pair(light: .system(.blue), dark: .rgb(red: 1, green: 2, blue: 3))])
        palette.begin(.text(.tags(TagField(mode: .editTags(TopicRecord(id: "t")), defined: colored, chips: [tag("work"), tag("gone")]))))
        XCTAssertEqual(palette.fieldChips.map(\.color), [.pair(light: .system(.blue), dark: .rgb(red: 1, green: 2, blue: 3)), nil],
                       "a Tag the Config no longer defines has no colour, so the chip keeps the palette's colour")
    }

    // MARK: New Topic and Edit Tags on a store

    /// `topics.tags` of the store tests, in this Config order.
    private let tagsConfig = "topics:\n  tags:\n    release: {}\n    backend: {}\n    ops: {}\n    docs: {}\n"

    @MainActor
    private func tagRowIDs(_ store: WorkspaceStore) -> [String] {
        store.palette.results.rows.map(\.id).filter { $0.hasPrefix("tag-") }
    }

    /// Waits until the store sent `count` requests and has their answers, and returns the last one.
    @MainActor
    private func sent(_ count: Int, on link: FakeEnvironmentLink, by store: WorkspaceStore) async -> EnvironmentRequest? {
        await eventually("the store did not send request \(count)") { link.requests.count >= count && !store.changingTopic }
        return link.requests.last
    }

    @MainActor
    func testALoneHashInNewTopicListsEveryConfigTagInConfigOrderAlsoTheOnesNoTopicHas() async throws {
        let app = try AppHarness(self, config: tagsConfig, topics: [AppHarness.topic("open", tags: ["release", "backend"])])
        try await app.recordsRead()
        let store = app.store
        store.presentNewTopic()
        store.palette.query = "Ship it #"
        XCTAssertEqual(tagRowIDs(store), ["tag-release", "tag-backend", "tag-ops", "tag-docs"])
        XCTAssertEqual(store.palette.results.rows.map(\.trailing), ["1 Topic", "1 Topic", "0 Topics", "0 Topics"])
    }

    @MainActor
    func testReturnOrTabOnATagRowMakesAChipAlsoOfATagThatNoTopicHasAndTakesTheDraftOutOfTheField() async throws {
        let app = try AppHarness(self, config: tagsConfig, topics: [AppHarness.topic("open", tags: ["release"])])
        try await app.recordsRead()
        let (store, link) = (app.store, app.link)
        store.presentNewTopic()
        store.palette.query = "Ship it #rel"
        XCTAssertEqual(tagRowIDs(store).first, "tag-release")
        store.palette.acceptSelected()
        XCTAssertEqual(store.palette.flow?.tagField?.chipField.chips, [tag("release")], "↩ on the Tag row did not make a chip")
        XCTAssertEqual(store.palette.query, "Ship it ")
        XCTAssertEqual(tagRowIDs(store), [], "the Tag rows stay without a draft")
        XCTAssertTrue(app.sentNothing, "↩ on a Tag row made the Topic")

        store.palette.query = "Ship it #doc"
        XCTAssertEqual(tagRowIDs(store), ["tag-docs"], "the Tag that no record has is not suggested")
        XCTAssertTrue(store.palette.handleFlow(KeyTrigger(modifiers: [], key: .special(.tab))))
        XCTAssertEqual(store.palette.flow?.tagField?.chipField.chips, [tag("release"), tag("docs")], "⇥ on the Tag row did not make a chip")
        XCTAssertEqual(store.palette.query, "Ship it ")
    }

    @MainActor
    func testEditTagsWritesTheChipsThatTheKeysLeaveAndAnEmptyFieldRemovesEveryTag() async throws {
        let app = try AppHarness(self, config: tagsConfig, topics: [AppHarness.topic("keys", tags: ["release", "backend", "ops"]), AppHarness.topic("empty", tags: ["ops", "backend"])])
        try await app.recordsRead()
        let (store, link) = (app.store, app.link)

        store.presentEditTags(of: "keys")
        XCTAssertEqual(store.palette.flow?.tagField?.chipField.chips, [tag("release"), tag("backend"), tag("ops")])
        XCTAssertTrue(store.palette.receiveChipKey(.left(caretAtStart: true)))
        XCTAssertTrue(store.palette.receiveChipKey(.deleteBackward(textIsEmpty: true)))
        XCTAssertEqual(store.palette.stepNote?.hasPrefix("Removes: #ops"), true, String(describing: store.palette.stepNote))
        store.palette.acceptSelected()
        let rest = await sent(1, on: link, by: store)
        XCTAssertEqual(rest, EnvironmentRequest(.tags(.set([tag("release"), tag("backend")])), target: .topic(.id("keys"))))
        XCTAssertEqual(try app.record("keys")?.tags, [tag("release"), tag("backend")])
        XCTAssertFalse(store.palette.isOpen, "↩ did not close Edit Tags")

        store.presentEditTags(of: "empty")
        let chips = store.palette.flow?.tagField?.chipField.chips ?? []
        XCTAssertEqual(Set(chips), [tag("ops"), tag("backend")])
        store.palette.back()
        XCTAssertEqual(store.palette.flow?.tagField?.chipField.chips, Array(chips.prefix(1)), "⌫ in the empty field did not remove the last chip")
        XCTAssertEqual(store.palette.stepNote?.hasPrefix("Removes: \(chips[1])"), true, String(describing: store.palette.stepNote))
        store.palette.back()
        XCTAssertEqual(store.palette.flow?.tagField?.chipField.chips, [])
        XCTAssertEqual(store.palette.breadcrumb, "empty › Edit Tags", "⌫ with no chip left the step")
        store.palette.acceptSelected()
        let none = await sent(2, on: link, by: store)
        XCTAssertEqual(none, EnvironmentRequest(.tags(.set([])), target: .topic(.id("empty"))))
        XCTAssertEqual(try app.record("empty")?.tags, [])
    }

    @MainActor
    func testEditTagsKeepsATagTheConfigNoLongerDefinesAsAChipThatItRemovesButNeverAddsAgain() async throws {
        let app = try AppHarness(self, config: tagsConfig, topics: [AppHarness.topic("orphan", tags: ["ops", "gone"])])
        try await app.recordsRead()
        let (store, link) = (app.store, app.link)
        store.presentEditTags(of: "orphan")
        XCTAssertEqual(store.palette.flow?.tagField?.chipField.chips, [tag("ops"), tag("gone")])
        store.palette.back()
        XCTAssertEqual(store.palette.flow?.tagField?.chipField.chips, [tag("ops")])
        store.palette.query = "gone"
        XCTAssertFalse(store.palette.handleFlow(KeyTrigger(modifiers: [], key: .character(" "))), "a space made a chip of the Tag")
        store.palette.query = "gone "
        XCTAssertEqual(store.palette.stepNote, "gone is not a Tag in topics.tags. Remove it, or add the Tag to the Config.")
        store.palette.acceptSelected()
        XCTAssertEqual(store.palette.flow?.tagField?.chipField.chips, [tag("ops")])
        XCTAssertTrue(app.sentNothing, "↩ wrote with a refused word in the field")
        store.palette.query = ""
        store.palette.acceptSelected()
        let request = await sent(1, on: link, by: store)
        XCTAssertEqual(request, EnvironmentRequest(.tags(.set([tag("ops")])), target: .topic(.id("orphan"))))
        XCTAssertEqual(try app.record("orphan")?.tags, [tag("ops")])
    }

    @MainActor
    func testWithNoTopicsTagsNewTopicKeepsHashWordsInTheTitleAndEditTagsIsNotOffered() async throws {
        let app = try AppHarness(self, config: "", topics: [AppHarness.topic("active", tags: ["ops"])])
        try await app.recordsRead()
        let (store, link) = (app.store, app.link)
        store.showTopic(.topic("active"))
        XCTAssertTrue(store.palette.commands.contains(.renameTopic), "the Topic is not active")
        XCTAssertFalse(store.palette.commands.contains(.editTags), "Edit Tags… is offered with no topics.tags")

        store.presentNewTopic()
        store.palette.query = "Fix #123 #ops"
        XCTAssertEqual(tagRowIDs(store), [], "a # word shows Tag rows with no topics.tags")
        XCTAssertEqual(store.palette.stepNote?.hasPrefix("Makes an empty Topic"), true, String(describing: store.palette.stepNote))
        store.palette.acceptSelected()
        let request = await sent(1, on: link, by: store)
        XCTAssertEqual(request, EnvironmentRequest(.create(title: "Fix #123 #ops", tags: nil)))
        XCTAssertEqual(try app.topics.read().records.first { $0.id != "active" }?.title, "Fix #123 #ops")
    }

    // MARK: The App Window

    /// The Config Tags of the Tag steps, in this order.
    private let appTags = "topics:\n  tags:\n" + ["release", "backend", "writing", "ops", "qa", "docs"].map { "    \($0): {}\n" }.joined()

    @MainActor
    func testReturnInNewTopicWritesTheTitleAndTheTagsAndGoesOnToAddASession() async throws {
        let app = try AppHarness(self, config: appTags)
        try await app.show(app.session("base"))
        app.palette.run("New Topic")
        XCTAssertEqual(app.palette.breadcrumb?.contains("New Topic"), true, "New Topic did not open")
        app.palette.type("Ship it #docs")
        app.palette.space()
        XCTAssertEqual(app.palette.chips, ["docs"], "a space did not make a chip")
        app.palette.type("Ship it #qa ")
        app.palette.accept()
        await app.sent(1)
        let made = try XCTUnwrap(app.topics.read().records.first, "New Topic did not write a record")
        XCTAssertEqual(made.title, "Ship it")
        XCTAssertEqual(made.tags, [tag("docs"), tag("qa")])
        await app.until("New Topic did not go on to Add a Session: \(app.palette.breadcrumb ?? "none")") {
            app.palette.breadcrumb?.contains("Add a Session") == true
        }
    }

    @MainActor
    func testReturnInEditTagsWritesTheChipsInConfigOrderAndTheTypedTags() async throws {
        let app = try AppHarness(self, config: appTags)
        try await app.showTopic("ed-write", tags: ["ops", "backend"])
        app.palette.run("Edit Tags…")
        XCTAssertEqual(app.palette.breadcrumb?.contains("ed-write › Edit Tags"), true, app.palette.breadcrumb ?? "Edit Tags did not open")
        XCTAssertEqual(app.palette.chips, ["backend", "ops"], "Edit Tags did not open with the Tags as chips, in Config order")
        app.palette.type("qa")
        app.palette.space()
        XCTAssertEqual(app.palette.chips, ["backend", "ops", "qa"], "a space did not make a chip")
        app.palette.type("#Docs ")
        app.palette.accept()
        await app.sent(1)
        XCTAssertFalse(app.palette.isOpen, "Return did not save and close")
        XCTAssertEqual(try app.record("ed-write")?.tags, [tag("backend"), tag("docs"), tag("ops"), tag("qa")])
    }

    @MainActor
    func testReturnOnATagRowInGoToFiltersByTheTagAndBackRemovesTheFilter() async throws {
        let app = try AppHarness(self, config: "topics:\n  tags:\n    gssect: {}\n    gfilter: {}\n    gplain: {color: green}\n    gempty: {}\n",
                                 topics: [AppHarness.topic("gf-open", order: 11, tags: ["gfilter"]),
                                          AppHarness.topic("gf-settled", order: 13, tags: ["gfilter"], settledAt: "2026-01-01T00:00:00Z"),
                                          AppHarness.topic("gf-other", order: 14)])
        try await app.show(app.session("base"))
        app.palette.open(.goTo, query: "#gfilter")
        app.palette.press("tag-gfilter")
        XCTAssertEqual(app.palette.chips, ["gfilter"], "Return on the Tag row did not make it a filter chip")
        XCTAssertEqual(app.palette.breadcrumb?.contains("Go to… › #gfilter"), true, app.palette.breadcrumb ?? "no breadcrumb")
        XCTAssertEqual(app.palette.query, "", "the filter did not clear the query")
        XCTAssertEqual(app.palette.rowIDs.sorted(), ["topic-gf-open", "topic-gf-settled"],
                       "the filter does not show exactly the Topics with the Tag, Settled too")
        app.palette.back()
        XCTAssertEqual(app.palette.chips, [], "Back did not remove the filter chip")
        XCTAssertTrue(app.palette.isOpen, "Back closed Go to…")
        XCTAssertNil(app.palette.breadcrumb, "the breadcrumb stayed after the filter went")
    }
}
