import GRDB
@testable import PocketCastsDataModel
@testable import PocketCastsServer
import PocketCastsUtils
import XCTest

final class SkipRepeatsTests: XCTestCase {
    private let podcastUuid = "skip-repeats-podcast"
    private let otherPodcastUuid = "skip-repeats-other-podcast"
    private let queue = QueueDelegate()
    private let upNextLimit = ServerSettings.autoAddToUpNextLimit()

    override func setUpWithError() throws {
        let dbPool = try DatabasePool(path: NSTemporaryDirectory().appending("\(UUID().uuidString).sqlite"))
        DataManager.shared = DataManager(dbQueue: GRDBQueue(dbPool: dbPool))
        ServerConfig.shared.playbackDelegate = queue
        ServerSettings.setAutoAddToUpNextLimit(100)

        for uuid in [podcastUuid, otherPodcastUuid] {
            let podcast = Podcast()
            podcast.uuid = uuid
            podcast.subscribed = 1
            podcast.addedDate = Date()
            podcast.setAutoAddToUpNext(setting: .addLast)
            DataManager.shared.save(podcast: podcast)
        }
        ServerSettings.setAutoAddSkipsRepeats(true, podcastUuid: podcastUuid)
    }

    override func tearDown() {
        ServerConfig.shared.playbackDelegate = nil
        ServerSettings.setAutoAddToUpNextLimit(upNextLimit)
        for uuid in [podcastUuid, otherPodcastUuid] {
            UserDefaults.standard.removeObject(forKey: ServerSettings.autoAddSkipsRepeatsKey(podcastUuid: uuid))
        }
    }

    // MARK: - Auto add

    func testRepeatsAreSkippedForGood() {
        addCandidate("repeat")
        addCandidate("new")

        process(["repeat": .isRepeat, "new": .isNew])
        XCTAssertEqual(queue.added, ["new"])

        process([:])
        XCTAssertEqual(queue.added, ["new"])
    }

    func testPodcastsWithoutTheSettingAreNotChecked() {
        addCandidate("repeat", podcastUuid: otherPodcastUuid)

        let checker = process(["repeat": .isRepeat])

        XCTAssertEqual(queue.added, ["repeat"])
        XCTAssertEqual(checker.checked, [])
    }

    func testAnEpisodeThatCantBeCheckedYetWaitsForTheNextRefresh() {
        addCandidate("waiting")
        addCandidate("new")
        addCandidate("queued")
        queue.added = ["queued"]

        process(["waiting": .tryLater, "new": .isNew])
        XCTAssertEqual(queue.added, ["queued", "new"])
        XCTAssertEqual(DataManager.shared.autoAddCandidates.candidates().map(\.episodeUuid), ["waiting"])

        process(["waiting": .isNew])
        XCTAssertEqual(queue.added, ["queued", "new", "waiting"])
        XCTAssertTrue(DataManager.shared.autoAddCandidates.candidates().isEmpty)
    }

    func testACheckThatTakesTooLongDoesNotAddTheEpisode() {
        addCandidate("slow")

        RefreshOperation(result: RefreshResult(), completionHandler: nil, repeatChecker: SlowChecker(), repeatCheckTimeout: 0.1).processAutoAddUpNextCandidates()
        XCTAssertEqual(queue.added, [])

        process(["slow": .isRepeat])
        XCTAssertEqual(queue.added, [])
        XCTAssertTrue(DataManager.shared.autoAddCandidates.candidates().isEmpty)
    }

    func testAnEpisodeThatCantBeCheckedForADayIsAdded() {
        addCandidate("old", addedDate: Date(timeIntervalSinceNow: -25 * 60 * 60))
        addCandidate("recent", addedDate: Date(timeIntervalSinceNow: -23 * 60 * 60))

        process(["old": .tryLater, "recent": .tryLater])

        XCTAssertEqual(queue.added, ["old"])
        XCTAssertEqual(DataManager.shared.autoAddCandidates.candidates().map(\.episodeUuid), ["recent"])
    }

    // MARK: - Prompt

    func testTitlesLabelledAsRepeats() {
        for title in ["The Paper Doll Club (Encore)", "Bowie, Jazz and the Unplayable Piano (Classic)", "[Re-run] Lemmings", "Lemmings (encore presentation)"] {
            XCTAssertTrue(RepeatEpisodeEvidence.isLabelledAsRepeat(title: title), title)
        }
        for title in ["The Encore", "A Classic (and Modern) Tale", "Why Classic Rock Won", "Lemmings (Classical)", nil] {
            XCTAssertFalse(RepeatEpisodeEvidence.isLabelledAsRepeat(title: title), title ?? "")
        }
    }

    func testAnswers() {
        for answer in ["REPEAT", "Repeat.", " **REPEAT**\n"] {
            XCTAssertEqual(RepeatEpisodePrompt.result(fromAnswer: answer), .isRepeat, answer)
        }
        for answer in ["NEW", "New.", "", "I can't tell if this is a repeat"] {
            XCTAssertEqual(RepeatEpisodePrompt.result(fromAnswer: answer), .isNew, answer)
        }
    }

    /// The model isn't asked when the wording is missing, or when it gives a full date from well before the release
    func testTheModelIsOnlyAskedAboutUnclearWording() async throws {
        let released = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 30)))
        let cummins = "An essay by the man at the centre of the 2018 Sandpaper scandal.\nIt's the latest in a string of revelations, eight years after it rocked Australian cricket."
        let cases: [(title: String, showNotes: String, asked: String?, expected: RepeatCheckResult)] = [
            ("2026 Picks: Are Chinese EVs a national security risk?", "On the cars.\nFirst published 14 July, 2026\nFeatured:", nil, .isRepeat),
            ("Guiding Lights", "Stories. This episode originally aired on October 25th, 2022. Hosted by Jay.", nil, .isRepeat),
            ("Can Pat Cummins survive Sandpapergate?", cummins, nil, .isNew),
            ("Think Fast", "This episode originally aired on December 28th, 2026.", "- This episode originally aired on December 28th, 2026.", .isRepeat),
            ("The Show", "About a show. The show is back, so we're revisiting our talk.", "- The show is back, so we're revisiting our talk.", .isRepeat),
            ("The Show", "It first aired on March 3, 1994 and changed television.", "- It first aired on March 3, 1994 and changed television.", .isRepeat)
        ]
        for testCase in cases {
            var prompts: [String] = []
            let (result, reason) = try await RepeatEpisodePrompt.judge(title: testCase.title, released: released, showNotes: testCase.showNotes) { _, prompt in
                prompts.append(prompt)
                return "REPEAT"
            }
            XCTAssertEqual(result, testCase.expected, testCase.showNotes)
            XCTAssertEqual(reason.isFromModel, testCase.asked != nil, testCase.showNotes)
            XCTAssertEqual(prompts.count, testCase.asked == nil ? 0 : 1, testCase.showNotes)
            if let asked = testCase.asked {
                XCTAssertTrue(try XCTUnwrap(prompts.first).hasSuffix("SENTENCES:\n" + asked), prompts.first ?? "")
            }
        }
    }

    func testTheReasonIsOnlyTheSentenceWithTheDate() async throws {
        let released = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 30)))

        let (_, reason) = try await RepeatEpisodePrompt.judge(title: "2026 Picks: Cars", released: released, showNotes: "On the cars.\nFirst published 14 July, 2026") { _, _ in "NEW" }

        XCTAssertEqual(reason, RepeatReason(sentences: ["First published 14 July, 2026"], isFromModel: false))
    }

    func testShowNotesBecomePlainText() {
        let html = "<p>This episode <b>originally</b> aired in&nbsp;2016</p>\n<p>Q&amp;A</p>"

        XCTAssertEqual(RepeatEpisodePrompt.plainText(fromHtml: html), "This episode originally aired in 2016\nQ&A")
    }

    func testShowNotesOfAPodcast() {
        let data = Data(#"{"podcast": {"episodes": [{"uuid": "1", "show_notes": "One"}, {"uuid": "2"}, {"uuid": "3", "show_notes": "Three"}]}}"#.utf8)

        XCTAssertEqual(RepeatEpisodePrompt.showNotes(fromPodcastShowInfo: data), ["1": "One", "2": "", "3": "Three"])
        XCTAssertEqual(RepeatEpisodePrompt.showNotes(fromPodcastShowInfo: Data("Not found".utf8)), [:])
    }

    // MARK: - Store

    func testAnswersAreKeptUntilThePromptChanges() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/repeats.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let found = expectation(forNotification: RepeatEpisodeStore.repeatFound, object: "repeat")
        let store = RepeatEpisodeStore(fileURL: file)
        let reason = RepeatReason(sentences: ["First published in 2018"], isFromModel: true)
        store.save(isRepeat: false, reason: reason, episodeUuid: "new")
        store.save(isRepeat: true, reason: reason, episodeUuid: "repeat")
        wait(for: [found], timeout: 5)

        let reloaded = RepeatEpisodeStore(fileURL: file)
        XCTAssertEqual(reloaded.isRepeat(episodeUuid: "repeat"), true)
        XCTAssertEqual(reloaded.isRepeat(episodeUuid: "new"), false)
        XCTAssertNil(reloaded.isRepeat(episodeUuid: "unchecked"))
        XCTAssertEqual(reloaded.repeatReason(episodeUuid: "repeat"), reason)
        XCTAssertNil(reloaded.repeatReason(episodeUuid: "new"))

        try Data(#"{"promptVersion": 0, "episodes": {"repeat": true}}"#.utf8).write(to: file)
        XCTAssertNil(RepeatEpisodeStore(fileURL: file).isRepeat(episodeUuid: "repeat"))
    }

    func testPromptHasTheReleaseDate() throws {
        let released = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 3)))

        XCTAssertTrue(RepeatEpisodePrompt.prompt(title: "Title", released: released, sentences: []).contains("RELEASED: December 3, 2026"))
        XCTAssertTrue(RepeatEpisodePrompt.prompt(title: "Title", released: nil, sentences: []).contains("RELEASED: unknown"))
    }

    // MARK: - Model

    /// Asks the real model, so it only runs where Apple Intelligence is turned on
    func testModelTellsRepeatsFromNewEpisodes() async throws {
        guard #available(iOS 26, *), RepeatEpisodeChecker.isAvailable else {
            throw XCTSkip("The on-device model isn't available here")
        }
        // Simulators on a Mac without the model still say that it's available
        do {
            _ = try await RepeatEpisodeChecker.askModel(instructions: "Answer with one word.", prompt: "Test")
        } catch {
            throw XCTSkip("The on-device model can't run here: \(error)")
        }

        let released = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 27)))
        let episodes: [(title: String, showNotes: String, expected: RepeatCheckResult)] = [
            ("Holiday Special", "This episode originally aired on December 13th, 2016. A special holiday hour of stories about unexpected gifts.", .isRepeat),
            ("The Hunting Wives", "The series just returned for a second season, so in this encore episode, we're revisiting our conversation about it.", .isRepeat),
            ("It's A Wonderful Life", "It's the holiday season, so we thought it was a perfect time to revisit our discussion about the movie.", .isRepeat),
            ("Replay: How to sleep better", "A sleep scientist on what keeps us awake, and what to do about it.", .isRepeat),
            ("2026 Picks: Are Chinese EVs a national security risk?", "A cyber security expert on what could be done to the cars. First published 14 July, 2026", .isRepeat),
            ("Can Pat Cummins survive Sandpapergate?", "The captain is under pressure following an essay by the man at the centre of the 2018 Sandpaper scandal. It's the latest in a string of revelations, eight years after it rocked Australian cricket.", .isNew),
            ("Think Fast", "This episode originally aired on December 25th, 2026. Two stories about quick thinking.", .isNew),
            ("The Coldest Case - Episode 1", "An investigative reporter revisits the murder of a college student, a long unsolved case from her hometown.", .isNew),
            ("Wisdom of the Ages", "In this hour, stories about growing up and revisiting aspects of childhood.", .isNew),
            ("The Dog Stars", "We talk about the new film. Listen to our earlier episodes: Spielberg revisits aliens, and Gladiator II.", .isNew),
            ("One year later", "The mayor took office a year ago. What has changed since? Produced by our metro team.", .isNew)
        ]
        for episode in episodes {
            let (result, reason) = try await RepeatEpisodePrompt.judge(title: episode.title, released: released, showNotes: episode.showNotes, ask: RepeatEpisodeChecker.askModel)
            XCTAssertEqual(result, episode.expected, "\(episode.title): \(reason)")
        }
    }

    // MARK: - Helpers

    private func addCandidate(_ uuid: String, podcastUuid: String? = nil, addedDate: Date = Date()) {
        let episode = Episode()
        episode.uuid = uuid
        episode.podcastUuid = podcastUuid ?? self.podcastUuid
        episode.playingStatus = PlayingStatus.notPlayed.rawValue
        episode.addedDate = addedDate
        DataManager.shared.save(episode: episode)
        DataManager.shared.autoAddCandidates.add(podcastUUID: episode.podcastUuid, episodeUUID: uuid)
    }

    @discardableResult
    private func process(_ results: [String: RepeatCheckResult]) -> FakeChecker {
        let checker = FakeChecker(results: results)
        RefreshOperation(result: RefreshResult(), completionHandler: nil, repeatChecker: checker).processAutoAddUpNextCandidates()
        return checker
    }
}

private final class FakeChecker: RepeatEpisodeChecking, @unchecked Sendable {
    private let results: [String: RepeatCheckResult]
    private(set) var checked: [String] = []

    init(results: [String: RepeatCheckResult]) {
        self.results = results
    }

    func check(podcastUuid: String, episodeUuid: String, title: String?, released: Date?) async -> RepeatCheckResult {
        checked.append(episodeUuid)
        return results[episodeUuid] ?? .isNew
    }
}

private struct SlowChecker: RepeatEpisodeChecking {
    func check(podcastUuid: String, episodeUuid: String, title: String?, released: Date?) async -> RepeatCheckResult {
        try? await Task.sleep(for: .seconds(1))
        return .isNew
    }
}

private final class QueueDelegate: ServerPlaybackDelegate {
    var added: [String] = []

    func inUpNext(episode: BaseEpisode?) -> Bool { added.contains(episode?.uuid ?? "") }
    func addToUpNext(episode: BaseEpisode, ignoringQueueLimit: Bool, toTop: Bool) { added.append(episode.uuid) }
    var upNextQueueCount: Int { added.count }

    var isPlaying: Bool { false }
    func removeLastEpisodeFromUpNext() {}
    var currentEpisode: BaseEpisode? { nil }
    func isCurrentEpisode(uuid: String) -> Bool { false }
    func isActivelyPlaying(episodeUuid: String) -> Bool { false }
    func queuePersistLocalCopyAsReplace() {}
    func queueRefreshList(checkForAutoDownload: Bool) {}
    func allEpisodesInQueue(includeNowPlaying: Bool) -> [BaseEpisode] { [] }
    func playingEpisodeChangedExternally() {}
    func upNextQueueChanged() {}
    func seekToFromSync(time: TimeInterval, syncChanges: Bool, startPlaybackAfterSeek: Bool) {}
}
