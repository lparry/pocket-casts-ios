import Foundation
import XCTest
@testable import podcasts

final class NameMentionsTests: XCTestCase {
    private func segments(_ lines: String...) -> [TranscriptSegment] {
        lines.enumerated().map { index, text in
            TranscriptSegment(start: TimeInterval(index), end: TimeInterval(index + 1), text: text)
        }
    }

    func testFindsEitherPhraseWhateverTheCase() {
        XCTAssertTrue(NameMentions.mentions(in: segments("Thanks to LUCAS PARRY for writing in.")))
        XCTAssertTrue(NameMentions.mentions(in: segments("It was like watching Evel Knievel jump the fountains.")))
    }

    func testFindsANameWithPunctuationOrExtraSpacesInIt() {
        XCTAssertTrue(NameMentions.mentions(in: segments("That was Lucas,   Parry.")))
        XCTAssertTrue(NameMentions.mentions(in: segments("Evel Knievel's best jump")))
    }

    func testFindsCommonMisspellings() {
        XCTAssertTrue(NameMentions.mentions(in: segments("Lucas Perry sent us an email.")))
        XCTAssertTrue(NameMentions.mentions(in: segments("Thanks Lukas Pary!")))
        XCTAssertTrue(NameMentions.mentions(in: segments("He jumped like Evil Kenevil.")))
        XCTAssertTrue(NameMentions.mentions(in: segments("an Evel Kanevel style stunt")))
    }

    func testOnlyMatchesWholeWords() {
        XCTAssertFalse(NameMentions.mentions(in: segments("Our guest is Lucas Parrish.")))
        XCTAssertFalse(NameMentions.mentions(in: segments("Nicolucas Parry")))
    }

    func testFindsANameSplitAcrossTwoLines() {
        XCTAssertTrue(NameMentions.mentions(in: segments("Our next guest is Lucas", "Parry, who joins us from home.")))
    }

    func testIgnoresHalfANameOrNeither() {
        XCTAssertFalse(NameMentions.mentions(in: segments("Lucas said hello.", "Then there was a parry and a riposte.")))
        XCTAssertFalse(NameMentions.mentions(in: segments("Evel was a stunt performer.", "Knievel is a surname.", "Nothing to see here.")))
        XCTAssertFalse(NameMentions.mentions(in: []))
    }

    func testSaysWhereEachNameIsSoItCanBeHighlighted() {
        XCTAssertEqual(NameMentions.mentionRanges(in: ["Thanks to Lucas, Perry for writing in."]), [0: [10..<15, 17..<22]])
        XCTAssertEqual(NameMentions.mentionRanges(in: ["Our next guest is Lucas", "Parry, who joins us"]), [0: [18..<23], 1: [0..<5]])
        XCTAssertEqual(NameMentions.mentionRanges(in: ["Our guest is Lucas Parrish.", "Lucas said hello."]), [:])
    }

    func testListsEachMentionWithTheNameHighlighted() {
        let rows = NameMentionRow.rows(in: segments("Hello", "Our next guest is Lucas", "Parry, who joins us", "Nothing here", " Evil Kenevil! "))

        XCTAssertEqual(rows.map(\.id), [1, 4], "A name split across two lines is one row")
        XCTAssertEqual(rows.map(\.start), [1, 4])
        XCTAssertEqual(String(rows[0].text.characters), "Our next guest is Lucas Parry, who joins us")
        XCTAssertEqual(String(rows[1].text.characters), "Evil Kenevil!")

        let highlighted = rows[1].text.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map { String(rows[1].text[$0.range].characters) }
        XCTAssertEqual(highlighted, ["Evil", "Kenevil"])
    }

    func testReadsTheSavedTranscriptOfThisFileOnly() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TranscriptStore(directory: directory)
        try store.save(segments("Hello Lucas Parry"), for: "mentioned", audioFileSize: 100, audioDuration: 1)
        try store.save(segments("Hello everyone"), for: "not-mentioned", audioFileSize: 100, audioDuration: 1)
        let mentions = NameMentions(transcriptStore: store)

        XCTAssertEqual(mentions.mentions(episodeUuid: "mentioned", audioFileSize: 100), true)
        XCTAssertEqual(mentions.mentions(episodeUuid: "not-mentioned", audioFileSize: 100), false)
        XCTAssertNil(mentions.mentions(episodeUuid: "mentioned", audioFileSize: 200), "A transcript of another file isn't this one's")
        XCTAssertNil(mentions.mentions(episodeUuid: "untranscribed", audioFileSize: 100))
    }

    func testFindsATranscriptSavedAfterItFirstLooked() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TranscriptStore(directory: directory)
        let mentions = NameMentions(transcriptStore: store)
        XCTAssertNil(mentions.mentions(episodeUuid: "episode", audioFileSize: 100))

        try store.save(segments("Evel Knievel"), for: "episode", audioFileSize: 100, audioDuration: 1)

        XCTAssertEqual(mentions.mentions(episodeUuid: "episode", audioFileSize: 100), true)
    }

    // MARK: - Hooks

    /// The lines in the Up Next rows that show the star. A rebase can drop one without anything failing to build.
    func testUpNextRowsShowTheStar() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Ad Skipping
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // PocketCastsTests
            .deletingLastPathComponent()
        for file in ["podcasts/PlayerCell.swift", "podcasts/UpNextNowPlayingCell.swift"] {
            let source = try String(contentsOf: repository.appendingPathComponent(file), encoding: .utf8)
            let body = try XCTUnwrap(AdZappingHookTests.body(of: "func populateFrom(episode: BaseEpisode)", in: source), "\(file) no longer has populateFrom(episode:): call NameMentionStarView.show(on:for:) wherever the row is given its episode now.")
            XCTAssertTrue(body.contains("NameMentionStarView.show(on: podcastImage, for: episode)"), "Up Next doesn't star episodes that mention a name: add `NameMentionStarView.show(on: podcastImage, for: episode)` back to populateFrom(episode:) in \(file).")
        }
    }
}
