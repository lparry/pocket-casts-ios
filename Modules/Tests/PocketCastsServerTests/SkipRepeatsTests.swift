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

    // MARK: - Prompt

    func testAnswers() {
        for answer in ["REPEAT", "Repeat.", " **REPEAT**\n"] {
            XCTAssertEqual(RepeatEpisodePrompt.result(fromAnswer: answer), .isRepeat, answer)
        }
        for answer in ["NEW", "New.", "", "I can't tell if this is a repeat"] {
            XCTAssertEqual(RepeatEpisodePrompt.result(fromAnswer: answer), .isNew, answer)
        }
    }

    func testARepeatNeedsWordsFromTheEpisodeThatSayItIsOne() async throws {
        let showNotes = "The man at the centre of the 2018 scandal. First published 14 July, 2026"
        let cases: [(quote: String, verdict: String, expected: RepeatCheckResult, questions: Int)] = [
            ("\"first published 14 July 2026.\"", "REPEAT", .isRepeat, 2),
            ("the 2018 scandal", "NEW", .isNew, 2),
            ("This episode originally aired in 2018", "REPEAT", .isNew, 1),
            ("NONE", "REPEAT", .isNew, 1),
            ("", "REPEAT", .isNew, 1)
        ]
        for testCase in cases {
            var prompts: [String] = []
            let (result, _) = try await RepeatEpisodePrompt.judge(title: "Title", released: nil, showNotes: showNotes) { _, prompt in
                prompts.append(prompt)
                return prompts.count == 1 ? testCase.quote : testCase.verdict
            }
            XCTAssertEqual(result, testCase.expected, testCase.quote)
            XCTAssertEqual(prompts.count, testCase.questions, testCase.quote)
            if prompts.count == 2 {
                XCTAssertFalse(prompts[1].contains("The man at the centre"), "The second question is only about the quote")
            }
        }
    }

    func testShowNotesBecomePlainText() {
        let showInfo = #"{"uuid": "1", "show_notes": "<p>This episode <b>originally</b> aired in&nbsp;2016.</p>\n<p>Q&amp;A</p>"}"#

        XCTAssertEqual(RepeatEpisodePrompt.showNotes(fromShowInfo: showInfo), "This episode originally aired in 2016. Q&A")
        XCTAssertNil(RepeatEpisodePrompt.showNotes(fromShowInfo: nil))
    }

    func testShowNotesOfOneEpisodeOfAPodcast() {
        let data = Data(#"{"podcast": {"episodes": [{"uuid": "1", "show_notes": "One"}, {"uuid": "2", "show_notes": "<p>First published 14 July</p>"}]}}"#.utf8)

        XCTAssertEqual(RepeatEpisodePrompt.showNotes(fromPodcastShowInfo: data, episodeUuid: "2"), "First published 14 July")
        XCTAssertNil(RepeatEpisodePrompt.showNotes(fromPodcastShowInfo: data, episodeUuid: "3"))
        XCTAssertNil(RepeatEpisodePrompt.showNotes(fromPodcastShowInfo: Data("Not found".utf8), episodeUuid: "1"))
    }

    // MARK: - Store

    func testAnswersAreKeptUntilThePromptChanges() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/repeats.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let found = expectation(forNotification: RepeatEpisodeStore.repeatFound, object: "repeat")
        let store = RepeatEpisodeStore(fileURL: file)
        store.save(isRepeat: false, episodeUuid: "new")
        store.save(isRepeat: true, episodeUuid: "repeat")
        wait(for: [found], timeout: 5)

        let reloaded = RepeatEpisodeStore(fileURL: file)
        XCTAssertEqual(reloaded.isRepeat(episodeUuid: "repeat"), true)
        XCTAssertEqual(reloaded.isRepeat(episodeUuid: "new"), false)
        XCTAssertNil(reloaded.isRepeat(episodeUuid: "unchecked"))

        try Data(#"{"promptVersion": 0, "episodes": {"repeat": true}}"#.utf8).write(to: file)
        XCTAssertNil(RepeatEpisodeStore(fileURL: file).isRepeat(episodeUuid: "repeat"))
    }

    func testLongShowNotesKeepTheirStartAndEnd() {
        let showNotes = "We're on a break. " + String(repeating: "x", count: 50000) + " Originally aired in 2016."

        let prompt = RepeatEpisodePrompt.prompt(title: "Title", released: nil, showNotes: showNotes)

        XCTAssertTrue(prompt.contains("We're on a break."))
        XCTAssertTrue(prompt.contains("Originally aired in 2016."))
        XCTAssertLessThan(prompt.count, RepeatEpisodePrompt.maxShowNotesLength + 100)
    }

    func testPromptHasTheReleaseDate() throws {
        let released = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 3)))

        XCTAssertTrue(RepeatEpisodePrompt.prompt(title: "Title", released: released, showNotes: nil).contains("RELEASED: December 3, 2026"))
        XCTAssertTrue(RepeatEpisodePrompt.prompt(title: "Title", released: nil, showNotes: nil).contains("RELEASED: unknown"))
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
            let (result, evidence) = try await RepeatEpisodePrompt.judge(title: episode.title, released: released, showNotes: episode.showNotes, ask: RepeatEpisodeChecker.askModel)
            XCTAssertEqual(result, episode.expected, "\(episode.title): \(evidence)")
        }
    }

    // MARK: - Helpers

    private func addCandidate(_ uuid: String, podcastUuid: String? = nil) {
        let episode = Episode()
        episode.uuid = uuid
        episode.podcastUuid = podcastUuid ?? self.podcastUuid
        episode.playingStatus = PlayingStatus.notPlayed.rawValue
        episode.addedDate = Date()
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
