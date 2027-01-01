import GRDB
import os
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

    // MARK: - Evidence

    func testRepeatsThatSaySo() {
        let titles = ["The Paper Doll Club (Encore)", "Bowie, Jazz and the Unplayable Piano (Classic)", "[Re-run] Lemmings", "Lemmings (encore presentation)", "Sports Gambling (Ep. 388 Rebroadcast)", "Encore: My life", "Listen Again: It Takes Time"]
        for title in titles {
            XCTAssertEqual(reason(title), RepeatReason(sentences: [title]), title)
        }

        let sentences = [
            "First published 14 July, 2026",
            "This episode originally aired on October 25th, 2022.",
            "In this episode, originally aired in 2018, we dive into the world of paper dolls.",
            "Original broadcast date: December 23, 2022.",
            "This is a repeat episode, it was first broadcast on September 21, 2020.",
            "(encore)",
            "In today's encore episode, a correspondent visits a hospital.",
            "On Election Day, we’re revisiting an episode about how things work down under.",
            "This week, we revisit our 2019 story about the history of the artificial lover.",
            "With the passage of the tax bill, we're re-airing that interview.",
            "This week, we bring you a favorite episode with a sociologist."
        ]
        for sentence in sentences {
            XCTAssertEqual(reason("The Show", "About a show.\n\(sentence)\nHosted by Jay."), RepeatReason(sentences: [sentence]), sentence)
        }
    }

    func testNewEpisodesThatMentionSomethingEarlier() {
        let episodes = [
            ("Behind the Scenes with Andrew Jarecki", "In this conversation, Malcolm sits down with Andrew Jarecki to discuss the making of the Oscar-nominated film and how it resonates with The Alabama Murders, the seven episode series Revisionist History released last year."),
            ("Mailbag: Yo-Yos, Sandboxes, and Encores", "Why do rock bands pretend like the show is over when everybody knows they’re coming back for an encore?\nYou can find all the music from the segment about encores in this YouTube playlist.\nJoin for exclusive bonus episodes of Decoder Ring and ad-free listening on all your favorite Slate podcasts."),
            ("Can Pat Cummins survive Sandpapergate?", "An essay by the man at the centre of the 2018 Sandpaper scandal.\nIt's the latest in a string of revelations, eight years after it rocked Australian cricket."),
            ("The Vigilante and the Air Traffic Controller", "The authorities scrambled to work out how to prevent a repeat of the disaster."),
            ("Think Fast", "This episode originally aired on December 28th, 2026."),
            ("The Coldest Case", "An investigative reporter revisits the murder of a college student. Next week we're revisiting the scene."),
            ("The Automat", "Plus, we revisit the story of when food advertising was revolutionized by motion."),
            ("Liar, Liar", "Editor’s note: Since this episode first aired, researchers have raised concerns about a number of studies."),
            ("Custer's Revenge", "Originally released as part of a series of games for the Atari 2600, it caused an outcry."),
            ("Why Classic Rock Won", "Listen to our favorite songs.")
        ]
        for (title, showNotes) in episodes {
            XCTAssertNil(reason(title, showNotes), title)
        }
    }

    func testRepeatsWithMuchTheSameTitleAndShowNotes() throws {
        let notes = "Most Australians know the story of Pauline Hanson, but her adviser James Ashby wields as much influence over the party."
        let released = try date(2026, 9, 21)
        let repeated = RepeatReason(sentences: [], earlierRelease: released)
        let earlier = EpisodeShowNotes(title: "The Populist: The favourite son | Episode 2 – Full Story podcast", released: released, text: notes)
        let others = [earlier] + ["Why are we shy?", "Time travel is possible", "What keeps data safe?"].map { EpisodeShowNotes(title: $0, released: released, text: $0) }

        for (title, showNotes) in [
            ("The Populist: The favourite son | Episode 2", notes),
            ("Summer Listening: The favourite son", notes),
            ("The favourite son", "Most Australians know Pauline Hanson. But her adviser James Ashby has as much influence within the party."),
            ("The favourite son behind Hanson", "This week: " + notes)
        ] {
            XCTAssertEqual(reason(title, showNotes, others: others), repeated, title)
        }
        for (title, showNotes) in [
            ("The Populist: The favourite son | Episode 3", notes),
            ("The Populist: The social contract | Episode 4", "The party was the first with a website, and its online game is among the most effective."),
            ("The favourite son", "How firstborn children are treated differently by their parents around the world."),
            ("How do fish sleep?", "Most Australians know the story of fish, but not how much they sleep.")
        ] {
            XCTAssertNil(reason(title, showNotes, others: others), title)
        }
        // The same episode, or one that was uploaded again
        XCTAssertNil(reason("The favourite son", notes, others: [EpisodeShowNotes(title: "The favourite son", released: try date(2026, 12, 29), text: notes)]))
    }

    func testBulletinsWithTheSameTitleEveryDayAreNew() throws {
        let bulletins = try (1 ... 20).map { day in
            EpisodeShowNotes(title: "Evening News", released: try date(2026, 12, day), text: "The latest headlines from around the country. Follow us on social media for updates.")
        }

        XCTAssertNil(reason("Evening News", bulletins[0].text, others: bulletins))
    }

    func testTheSameEpisodeInAnotherPodcast() {
        let notes = "Victorian voters sent the government a message. The treasurer speaks with the political editor about inflation."
        let filler = ["Why are we shy?", "Time travel is possible", "What keeps data safe?"].map { EpisodeShowNotes(title: $0, released: nil, text: $0) }
        let episode = EpisodeShowNotes(title: "Jim Chalmers on Labor’s ‘disaster’ in Victoria – Full Story podcast", released: nil, text: notes)
        let copy = EpisodeShowNotes(title: "Jim Chalmers on Labor's 'disaster' in Victoria", released: nil, text: notes + " Read more at the Guardian.")
        let other = EpisodeShowNotes(title: "Jim Chalmers on the budget", released: nil, text: "The treasurer answers his critics after handing down the budget.")
        let (podcast, otherPodcast) = (showNotes([episode] + filler), showNotes([copy, other]))

        XCTAssertTrue(podcast.isSame(episode, copy, from: otherPodcast))
        XCTAssertTrue(otherPodcast.isSame(copy, episode, from: podcast))
        XCTAssertFalse(podcast.isSame(episode, other, from: otherPodcast))
    }

    func testTwoPodcastsWithTheirOwnEpisodesAboutASubjectAreNotCopies() {
        let first = EpisodeShowNotes(title: "The Wright Brothers", released: nil, text: "Orville and Wilbur Wright were not trained professionals, but they were rigorous experimenters who ended up changing the world.")
        let second = EpisodeShowNotes(title: "The Wright Brothers", released: nil, text: "104 years ago this week, Wilbur and Orville Wright managed to coax their spruce biplane off the North Carolina sand for twelve seconds.")

        XCTAssertFalse(showNotes([first]).isSame(first, second, from: showNotes([second])))
    }

    func testEpisodesOfOtherPodcastsAreFoundByTheirTitles() {
        for (uuid, title, podcast) in [
            ("match", "Aeroplanes and Bulldozers", otherPodcastUuid),
            ("other title", "The Populist | Episode 1", otherPodcastUuid),
            ("same podcast", "Aeroplanes and bulldozers", podcastUuid)
        ] {
            addEpisode(uuid, title: title, podcastUuid: podcast)
        }

        let episodes = ["Aeroplanes and bulldozers | Episode 1", "The favourite son | Episode 2"].map {
            EpisodeShowNotes(title: "The Populist: " + $0, released: nil, text: "")
        }
        let found = RepeatEpisodeChecker.episodesWithSimilarTitle(to: episodes[0], in: showNotes(episodes), podcastUuid: podcastUuid)
        XCTAssertEqual(found.map(\.uuid), ["match"])
    }

    func testACopyInAnotherPodcastOnlyCountsWhileTheListenerHasIt() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/repeats.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let other = try XCTUnwrap(DataManager.shared.findPodcast(uuid: otherPodcastUuid))
        other.title = "The Populist"
        DataManager.shared.save(podcast: other)
        addEpisode("first", title: nil, podcastUuid: otherPodcastUuid)
        addEpisode("second", title: nil, podcastUuid: podcastUuid)
        let first = try XCTUnwrap(EpisodeCopy(episodeUuid: "first", podcastUuid: otherPodcastUuid, released: date(2026, 12, 20)))
        let second = try XCTUnwrap(EpisodeCopy(episodeUuid: "second", podcastUuid: podcastUuid, released: date(2026, 12, 21)))

        RepeatEpisodeStore(fileURL: file).save(copies: [first], of: second)
        let store = RepeatEpisodeStore(fileURL: file)
        XCTAssertNil(store.isRepeat(episodeUuid: "second"))
        store.save(isRepeat: false, episodeUuid: "second")
        XCTAssertEqual(store.isRepeat(episodeUuid: "second"), false)

        queue.added = ["first"]
        XCTAssertEqual(store.isRepeat(episodeUuid: "second"), true)
        XCTAssertEqual(store.repeatReason(episodeUuid: "second"), RepeatReason(sentences: [], earlierRelease: first.released, podcast: "The Populist"))
        XCTAssertNil(store.isRepeat(episodeUuid: "first"))

        // Of two in Up Next, only the later one is a repeat
        queue.added = ["first", "second"]
        XCTAssertEqual(store.isRepeat(episodeUuid: "second"), true)
        XCTAssertNil(store.isRepeat(episodeUuid: "first"))

        queue.added = ["second"]
        XCTAssertEqual(store.isRepeat(episodeUuid: "second"), false)
        XCTAssertEqual(store.isRepeat(episodeUuid: "first"), true)

        queue.added = []
        XCTAssertNil(store.isRepeat(episodeUuid: "first"))
        DataManager.shared.setEpisodePlaybackInteractionDate(interactionDate: Date(), episodeUuid: "first")
        XCTAssertEqual(store.isRepeat(episodeUuid: "second"), true)
    }

    func testOneOfTwoCopiesReleasedAtTheSameTimeIsARepeat() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/repeats.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        addEpisode("first", title: nil, podcastUuid: otherPodcastUuid)
        addEpisode("second", title: nil, podcastUuid: podcastUuid)
        let released = try date(2026, 12, 20)
        let first = try XCTUnwrap(EpisodeCopy(episodeUuid: "first", podcastUuid: otherPodcastUuid, released: released))
        let second = try XCTUnwrap(EpisodeCopy(episodeUuid: "second", podcastUuid: podcastUuid, released: released))
        let store = RepeatEpisodeStore(fileURL: file)
        store.save(copies: [second], of: first)

        // Both come in one refresh: the one that's added first is new, and then the other one is a repeat
        XCTAssertNil(store.isRepeat(episodeUuid: "first"))
        queue.added = ["first"]
        XCTAssertEqual(store.isRepeat(episodeUuid: "second"), true)

        queue.added = ["first", "second"]
        XCTAssertEqual(["first", "second"].filter { store.isRepeat(episodeUuid: $0) == true }.count, 1)
    }

    func testOnlyRecentEpisodesWaitForTheirShowNotes() {
        XCTAssertEqual(RepeatEpisodeChecker.resultWithoutShowNotes(released: Date(timeIntervalSinceNow: -60 * 60)), .tryLater)
        XCTAssertEqual(RepeatEpisodeChecker.resultWithoutShowNotes(released: nil), .tryLater)
        XCTAssertEqual(RepeatEpisodeChecker.resultWithoutShowNotes(released: Date(timeIntervalSinceNow: -7 * 24 * 60 * 60)), .isNew)
    }

    func testShowNotesAreKeptWhenTheServerNoLongerHasThem() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let notes = "How a small town in Tasmania became the centre of the world's poppy industry."
        let old = EpisodeShowNotes(title: "The poppy town", released: try date(2025, 12, 1), text: notes)
        let fresh = EpisodeShowNotes(title: "Summer Listening: The poppy town", released: try date(2026, 12, 30), text: notes)
        let others = ["Why are we shy?", "Time travel is possible"].map { EpisodeShowNotes(title: $0, released: nil, text: $0) }

        _ = await ShowNotesArchive(folder: folder).add(PodcastShowNotes(episodes: ["old": old, "a": others[0]]), podcastUuid: podcastUuid)
        let archive = ShowNotesArchive(folder: folder)
        let all = await archive.add(PodcastShowNotes(episodes: ["fresh": fresh, "a": EpisodeShowNotes(title: "Why are we shy?", released: nil, text: ""), "b": others[1]]), podcastUuid: podcastUuid)

        XCTAssertEqual(Set(all.episodes.keys), ["old", "fresh", "a", "b"])
        XCTAssertEqual(all.episodes["a"]?.text, "Why are we shy?")
        XCTAssertEqual(RepeatEpisodeEvidence.reason(episode: fresh, in: all)?.earlierRelease, old.released)

        // A server problem doesn't lose anything
        let afterProblem = await archive.add(PodcastShowNotes(), podcastUuid: podcastUuid)
        XCTAssertEqual(afterProblem.episodes.count, 4)
        let unknown = await archive.showNotes(podcastUuid: otherPodcastUuid)
        XCTAssertNil(unknown)
    }

    func testTheListeningHistoryIsDownloadedOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = ShowNotesArchive(folder: folder)
        func played(_ uuid: String, _ date: Date) -> Episode {
            let episode = Episode()
            episode.uuid = uuid
            episode.podcastUuid = podcastUuid
            episode.lastPlaybackInteractionDate = date
            return episode
        }
        let downloaded = try date(2026, 12, 20)
        let history = [played("here", try date(2026, 12, 25)), played("gone from the server", try date(2026, 12, 10))]

        let before = await archive.podcastsToDownload(history: history)
        XCTAssertEqual(before, [podcastUuid])

        _ = await archive.add(PodcastShowNotes(episodes: ["here": EpisodeShowNotes(title: "Here", released: nil, text: "Here")]), podcastUuid: podcastUuid, date: downloaded)
        let after = await archive.podcastsToDownload(history: history)
        XCTAssertEqual(after, [])

        let playedSince = await archive.podcastsToDownload(history: history + [played("new", try date(2026, 12, 21))])
        XCTAssertEqual(playedSince, [podcastUuid])
    }

    func testShowNotesOfPlayedEpisodesAreSavedFromTheListeningHistory() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        addEpisode("played", title: "Played", podcastUuid: otherPodcastUuid)
        addEpisode("not played", title: "Not played", podcastUuid: podcastUuid)
        DataManager.shared.setEpisodePlaybackInteractionDate(interactionDate: Date(), episodeUuid: "played")
        let archive = ShowNotesArchive(folder: folder)
        let downloads = OSAllocatedUnfairLock(initialState: [String]())
        let download: @Sendable (String) async throws -> PodcastShowNotes = { podcastUuid in
            let count = downloads.withLock { $0.append(podcastUuid); return $0.count }
            if count == 1 { throw URLError(.notConnectedToInternet) }
            return PodcastShowNotes(episodes: ["played": EpisodeShowNotes(title: "Played", released: nil, text: "Notes")])
        }

        // The first download fails, so it's tried again the next time, and then it's done
        for expected in [1, 2, 2] {
            await archive.saveListeningHistory(download: download)
            XCTAssertEqual(downloads.withLock { $0 }, Array(repeating: otherPodcastUuid, count: expected))
        }
        let saved = await archive.showNotes(podcastUuid: otherPodcastUuid)
        XCTAssertEqual(saved?.episodes["played"]?.text, "Notes")
    }

    func testShowNotesBecomePlainText() {
        let html = "<p>This episode <b>originally</b> aired in&nbsp;2016</p>\n<p>Q&amp;A</p>"

        XCTAssertEqual(RepeatEpisodeChecker.plainText(fromHtml: html), "This episode originally aired in 2016\nQ&A")
    }

    func testShowNotesOfAPodcast() {
        let data = Data(#"{"podcast": {"episodes": [{"uuid": "1", "title": "First", "published": "2026-12-28T08:00:00Z", "show_notes": "<p>One</p>"}, {"uuid": "2"}]}}"#.utf8)

        let episodes = RepeatEpisodeChecker.showNotes(fromPodcastShowInfo: data).episodes
        XCTAssertEqual(episodes["1"]?.title, "First")
        XCTAssertEqual(episodes["1"]?.released, Date(timeIntervalSince1970: 1_798_444_800))
        XCTAssertEqual(episodes["1"]?.text, "One")
        XCTAssertEqual(episodes["2"]?.text, "")
        XCTAssertTrue(RepeatEpisodeChecker.showNotes(fromPodcastShowInfo: Data("Not found".utf8)).episodes.isEmpty)
    }

    // MARK: - Models

    func testOnlyWhatTheOnDeviceModelSuspectsGoesToOpenRouter() async throws {
        let episode = EpisodeShowNotes(title: "Lemmings", released: try date(2026, 12, 30), text: "One from a while ago.")
        let isRepeat = RepeatEpisodeModels.Answer(isRepeat: true, quote: "One from a while ago.")
        let isNew = RepeatEpisodeModels.Answer(isRepeat: false, quote: "")

        for (suspected, answer, expected) in [
            (true, isRepeat, RepeatReason(sentences: ["One from a while ago."], model: "a/model")),
            (true, isNew, nil),
            (false, isRepeat, nil)
        ] {
            let asked = OSAllocatedUnfairLock(initialState: [String]())
            let models = RepeatEpisodeModels(model: "a/model", suspects: { _ in suspected }, confirm: { prompt in
                asked.withLock { $0.append(prompt) }
                return answer
            })

            let reason = try await models.reason(episode: episode)
            XCTAssertEqual(reason, expected)
            XCTAssertEqual(asked.withLock { $0 }, suspected ? ["TITLE: Lemmings\nRELEASED: December 30, 2026\n\nSHOW NOTES:\nOne from a while ago."] : [])
        }
    }

    func testNothingIsAskedWithoutAnOpenRouterKey() async {
        let models = RepeatEpisodeModels(model: nil, suspects: { _ in
            XCTFail("The on-device model was asked")
            return true
        }, confirm: { _ in RepeatEpisodeModels.Answer(isRepeat: true, quote: "") })

        do {
            _ = try await models.reason(episode: EpisodeShowNotes(title: "Lemmings", released: nil, text: ""))
            XCTFail("It was judged")
        } catch {
            XCTAssertEqual((error as? RepeatEpisodeModels.Failure)?.canTryLater, false)
        }
    }

    func testOnDeviceAnswers() {
        for answer in ["MAYBE", " maybe.", "**MAYBE**"] {
            XCTAssertTrue(RepeatEpisodeModels.isSuspected(answer: answer), answer)
        }
        for answer in ["NEW", "", "It may be"] {
            XCTAssertFalse(RepeatEpisodeModels.isSuspected(answer: answer), answer)
        }
    }

    func testOpenRouterRequestsSayThatTheyAreReplayChecks() throws {
        let request = try RepeatEpisodeOpenRouter(apiKey: "key", model: "a/model").request(instructions: "", prompt: "")

        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "HTTP-Referer"), "https://pocket-casts-replay-check.example.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-OpenRouter-Title"), "Pocket Casts Replay Check")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-OpenRouter-App-Visibility"), "hidden")
    }

    func testOpenRouterAnswers() throws {
        let data = Data(#"{"choices": [{"message": {"content": "{\"is_repeat\": true, \"quote\": \"An oldie.\"}"}}]}"#.utf8)

        XCTAssertEqual(try RepeatEpisodeOpenRouter.answer(from: data, statusCode: 200), RepeatEpisodeModels.Answer(isRepeat: true, quote: "An oldie."))
    }

    func testOpenRouterFailuresThatCanClearUpAreTriedAgain() {
        for (json, statusCode, canTryLater) in [
            (#"{"error": {"message": "No credits", "code": 402}}"#, 402, true),
            ("Bad gateway", 502, true),
            (#"{"error": {"message": "Provider failed"}}"#, 200, true),
            (#"{"error": {"message": "No such model", "code": 404}}"#, 404, false),
            (#"{"choices": [{"message": {"content": "{\"is_rep"}}]}"#, 200, false)
        ] {
            XCTAssertThrowsError(try RepeatEpisodeOpenRouter.answer(from: Data(json.utf8), statusCode: statusCode), json) { error in
                XCTAssertEqual((error as? RepeatEpisodeModels.Failure)?.canTryLater, canTryLater, json)
            }
        }
    }

    // MARK: - Store

    func testAnswersAreKeptUntilTheRulesChange() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/repeats.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let found = expectation(forNotification: RepeatEpisodeStore.repeatFound, object: "repeat")
        let store = RepeatEpisodeStore(fileURL: file)
        let reason = RepeatReason(sentences: ["First published in 2018"], earlierRelease: Date(timeIntervalSince1970: 0))
        store.save(isRepeat: false, reason: reason, episodeUuid: "new")
        store.save(isRepeat: true, reason: reason, episodeUuid: "repeat")
        wait(for: [found], timeout: 5)

        let reloaded = RepeatEpisodeStore(fileURL: file)
        XCTAssertEqual(reloaded.isRepeat(episodeUuid: "repeat"), true)
        XCTAssertEqual(reloaded.isRepeat(episodeUuid: "new"), false)
        XCTAssertNil(reloaded.isRepeat(episodeUuid: "unchecked"))
        XCTAssertEqual(reloaded.repeatReason(episodeUuid: "repeat"), reason)
        XCTAssertNil(reloaded.repeatReason(episodeUuid: "new"))

        try Data(#"{"rulesVersion": 0, "episodes": {"repeat": true}, "reasons": {}}"#.utf8).write(to: file)
        XCTAssertNil(RepeatEpisodeStore(fileURL: file).isRepeat(episodeUuid: "repeat"))
    }

    // MARK: - Helpers

    private func reason(_ title: String, _ showNotes: String = "", others: [EpisodeShowNotes] = []) -> RepeatReason? {
        let episode = EpisodeShowNotes(title: title, released: try? date(2026, 12, 30), text: showNotes)
        return RepeatEpisodeEvidence.reason(episode: episode, in: self.showNotes(others + [episode]))
    }

    private func showNotes(_ episodes: [EpisodeShowNotes]) -> PodcastShowNotes {
        PodcastShowNotes(episodes: Dictionary(uniqueKeysWithValues: episodes.enumerated().map { ("\($0)", $1) }))
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try XCTUnwrap(Calendar.current.date(from: DateComponents(year: year, month: month, day: day)))
    }

    private func addEpisode(_ uuid: String, title: String?, podcastUuid: String) {
        let episode = Episode()
        episode.uuid = uuid
        episode.title = title
        episode.podcastUuid = podcastUuid
        episode.addedDate = Date()
        DataManager.shared.save(episode: episode)
    }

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
