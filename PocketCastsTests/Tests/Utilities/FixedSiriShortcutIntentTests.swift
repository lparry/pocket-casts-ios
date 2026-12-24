import XCTest
@testable import podcasts

final class FixedSiriShortcutIntentTests: XCTestCase {
    @MainActor
    func testExtendSleepTimerUsesFiveMinutesByDefault() async throws {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        try await ExtendSleepTimerIntent().perform(using: performer)

        XCTAssertEqual(performer.performedActions, [.extendSleepTimer(minutes: 5)])
    }

    @MainActor
    func testExtendSleepTimerPreservesMigratedMinutes() async throws {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        try await ExtendSleepTimerIntent(minutes: 12).perform(using: performer)

        XCTAssertEqual(performer.performedActions, [.extendSleepTimer(minutes: 12)])
    }

    @MainActor
    func testExtendSleepTimerRejectsNonPositiveMinutes() async {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        do {
            try await ExtendSleepTimerIntent(minutes: 0).perform(using: performer)
            XCTFail("Expected extend sleep timer to reject non-positive minutes")
        } catch {
            XCTAssertEqual(error as? ExtendSleepTimerIntentError, .invalidMinutes)
        }
        XCTAssertTrue(performer.performedActions.isEmpty)
    }

    @MainActor
    func testExtendSleepTimerRejectsMinutesAboveTheAppLimit() async {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        do {
            try await ExtendSleepTimerIntent(minutes: 10_000).perform(using: performer)
            XCTFail("Expected extend sleep timer to reject minutes above the app limit")
        } catch {
            XCTAssertEqual(error as? ExtendSleepTimerIntentError, .invalidMinutes)
        }
        XCTAssertTrue(performer.performedActions.isEmpty)
    }

    @MainActor
    func testExtendSleepTimerFailsWhenThereIsNoActiveTimer() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .unavailable)

        do {
            try await ExtendSleepTimerIntent().perform(using: performer)
            XCTFail("Expected extend sleep timer to fail")
        } catch {
            XCTAssertEqual(error as? ExtendSleepTimerIntentError, .noActiveTimer)
        }
        XCTAssertEqual(performer.performedActions, [.extendSleepTimer(minutes: 5)])
    }

    @MainActor
    func testResumePlaybackPerformsResumeAction() async throws {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        try await ResumePlaybackIntent().perform(using: performer)

        XCTAssertEqual(performer.performedActions, [.resumePlayback])
    }

    @MainActor
    func testResumePlaybackFailsWhenThereIsNoEpisodeToResume() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .unavailable)

        do {
            try await ResumePlaybackIntent().perform(using: performer)
            XCTFail("Expected resume playback to fail")
        } catch {
            XCTAssertEqual(error as? ResumePlaybackIntentError, .noEpisode)
        }
        XCTAssertEqual(performer.performedActions, [.resumePlayback])
    }

    @MainActor
    func testResumePlaybackReportsPlaybackFailureSeparatelyFromMissingContent() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .playbackFailed)

        do {
            try await ResumePlaybackIntent().perform(using: performer)
            XCTFail("Expected resume playback to report playback failure")
        } catch {
            XCTAssertEqual(error as? ResumePlaybackIntentError, .playbackFailed)
        }
        XCTAssertEqual(performer.performedActions, [.resumePlayback])
    }

    @MainActor
    func testResumePlaybackWaitsForPlaybackToStart() async {
        let playbackStarter = RecordingFixedSiriShortcutPlaybackStarter(playbackStarted: true)

        let started = await SiriShortcutsManager.shared.resumePlayback(using: playbackStarter)

        XCTAssertEqual(started, .success)
        XCTAssertEqual(playbackStarter.startPlaybackCallCount, 1)
    }

    @MainActor
    func testResumePlaybackReportsPlaybackStartupFailure() async {
        let playbackStarter = RecordingFixedSiriShortcutPlaybackStarter(playbackStarted: false)

        let started = await SiriShortcutsManager.shared.resumePlayback(using: playbackStarter)

        XCTAssertEqual(started, .playbackFailed)
        XCTAssertEqual(playbackStarter.startPlaybackCallCount, 1)
    }

    @MainActor
    func testResumePlaybackDoesNotStartWithoutACurrentEpisode() async {
        let playbackStarter = RecordingFixedSiriShortcutPlaybackStarter(hasCurrentEpisode: false)

        let started = await SiriShortcutsManager.shared.resumePlayback(using: playbackStarter)

        XCTAssertEqual(started, .unavailable)
        XCTAssertEqual(playbackStarter.startPlaybackCallCount, 0)
    }

    @MainActor
    func testPlayEpisodeReturnsSuccessAfterPlaybackStarts() async throws {
        let intent = PlayEpisodeIntent(episodeUuid: "episode-uuid")
        var playedEpisodeUUID: String?

        try await intent.perform { episodeUUID in
            playedEpisodeUUID = episodeUUID
            return true
        }

        XCTAssertEqual(playedEpisodeUUID, "episode-uuid")
    }

    @MainActor
    func testPlayEpisodeReportsPlaybackFailure() async {
        let intent = PlayEpisodeIntent(episodeUuid: "episode-uuid")

        do {
            try await intent.perform { _ in false }
            XCTFail("Expected Play Episode to report playback failure")
        } catch {
            XCTAssertEqual(error as? PlayEpisodeIntentError, .playbackFailed)
        }
    }

    func testEffectsPlayerWithoutALoadedEpisodeCompletesWithFailure() async {
        let player = EffectsPlayer()
        let failure = expectation(description: "Playback failure is reported")
        let completion = expectation(description: "Playback does not report success")
        completion.isInverted = true

        player.play(
            completion: { completion.fulfill() },
            failure: { failure.fulfill() }
        )

        await fulfillment(of: [failure, completion], timeout: 1)
    }

    @MainActor
    func testPausePlaybackPerformsPauseAction() async throws {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        try await PausePlaybackIntent().perform(using: performer)

        XCTAssertEqual(performer.performedActions, [.pausePlayback])
    }

    @MainActor
    func testPausePlaybackFailsWhenNothingIsPlaying() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .unavailable)

        do {
            try await PausePlaybackIntent().perform(using: performer)
            XCTFail("Expected pause playback to fail")
        } catch {
            XCTAssertEqual(error as? PausePlaybackIntentError, .nothingPlaying)
        }
        XCTAssertEqual(performer.performedActions, [.pausePlayback])
    }

    @MainActor
    func testPauseCurrentPlaybackIsUnavailableWhenNothingIsPlaying() {
        let playbackPauser = RecordingFixedSiriShortcutPlaybackPauser(isPlaying: false)

        let result = SiriShortcutsManager.shared.pauseCurrentPlayback(using: playbackPauser)

        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(playbackPauser.pauseCallCount, 0)
    }

    @MainActor
    func testPauseCurrentPlaybackPausesWhenPlaying() {
        let playbackPauser = RecordingFixedSiriShortcutPlaybackPauser(isPlaying: true)
        defer { AnalyticsPlaybackHelper.shared.currentSource = nil }

        let result = SiriShortcutsManager.shared.pauseCurrentPlayback(using: playbackPauser)

        XCTAssertEqual(result, .success)
        XCTAssertEqual(playbackPauser.pauseCallCount, 1)
    }

    @MainActor
    func testPausePlaybackDoesNotChangePlaybackSourceWhenAlreadyPaused() {
        let playbackPauser = RecordingFixedSiriShortcutPlaybackPauser(isPlaying: false)
        AnalyticsPlaybackHelper.shared.currentSource = .unknown
        defer { AnalyticsPlaybackHelper.shared.currentSource = nil }

        let result = SiriShortcutsManager.shared.pausePlayback(using: playbackPauser)

        XCTAssertEqual(result, .success)
        XCTAssertEqual(AnalyticsPlaybackHelper.shared.currentSource, .unknown)
        XCTAssertEqual(playbackPauser.pauseCallCount, 1)
    }

    @MainActor
    func testPlayUpNextPerformsPlayUpNextAction() async throws {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        try await PlayUpNextIntent().perform(using: performer)

        XCTAssertEqual(performer.performedActions, [.playUpNext])
    }

    @MainActor
    func testPlayUpNextFailsWhenThereIsNoNextEpisode() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .unavailable)

        do {
            try await PlayUpNextIntent().perform(using: performer)
            XCTFail("Expected Play Up Next to fail")
        } catch {
            XCTAssertEqual(error as? PlayUpNextIntentError, .noEpisode)
        }
        XCTAssertEqual(performer.performedActions, [.playUpNext])
    }

    @MainActor
    func testPlayUpNextReportsPlaybackFailureSeparatelyFromMissingContent() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .playbackFailed)

        do {
            try await PlayUpNextIntent().perform(using: performer)
            XCTFail("Expected Play Up Next to report playback failure")
        } catch {
            XCTAssertEqual(error as? PlayUpNextIntentError, .playbackFailed)
        }
        XCTAssertEqual(performer.performedActions, [.playUpNext])
    }

    @MainActor
    func testPlayUpNextWaitsForNextEpisodeToStart() async {
        let upNextPlayer = RecordingFixedSiriShortcutUpNextPlayer(playbackStarted: true)

        let started = await SiriShortcutsManager.shared.playUpNext(using: upNextPlayer)

        XCTAssertEqual(started, .success)
        XCTAssertEqual(upNextPlayer.startNextEpisodeCallCount, 1)
    }

    @MainActor
    func testPlayUpNextReportsPlaybackStartupFailure() async {
        let upNextPlayer = RecordingFixedSiriShortcutUpNextPlayer(playbackStarted: false)

        let started = await SiriShortcutsManager.shared.playUpNext(using: upNextPlayer)

        XCTAssertEqual(started, .playbackFailed)
        XCTAssertEqual(upNextPlayer.startNextEpisodeCallCount, 1)
    }

    @MainActor
    func testPlaySuggestedPerformsPlaySuggestedAction() async throws {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        try await PlaySuggestedIntent().perform(using: performer)

        XCTAssertEqual(performer.performedActions, [.playSuggested])
    }

    @MainActor
    func testPlaySuggestedRequiresSignInBeforePerformingAction() async {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        do {
            try await PlaySuggestedIntent().perform(using: performer, isUserLoggedIn: false)
            XCTFail("Expected Play Suggested to require sign in")
        } catch {
            XCTAssertEqual(error as? PlaySuggestedIntentError, .signInRequired)
        }
        XCTAssertTrue(performer.performedActions.isEmpty)
    }

    @MainActor
    func testPlaySuggestedFailsWhenNoSuggestionIsAvailable() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .unavailable)

        do {
            try await PlaySuggestedIntent().perform(using: performer)
            XCTFail("Expected Play Suggested to fail")
        } catch {
            XCTAssertEqual(error as? PlaySuggestedIntentError, .unavailable)
        }
        XCTAssertEqual(performer.performedActions, [.playSuggested])
    }

    @MainActor
    func testPlaySuggestedReportsPlaybackFailureSeparatelyFromMissingContent() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .playbackFailed)

        do {
            try await PlaySuggestedIntent().perform(using: performer)
            XCTFail("Expected Play Suggested to report playback failure")
        } catch {
            XCTAssertEqual(error as? PlaySuggestedIntentError, .playbackFailed)
        }
        XCTAssertEqual(performer.performedActions, [.playSuggested])
    }

    @MainActor
    func testPlaySuggestedWaitsForEpisodeToStart() async {
        let suggestedEpisodePlayer = RecordingFixedSiriShortcutSuggestedEpisodePlayer(playbackStarted: true)

        let started = await SiriShortcutsManager.shared.playRecommendedEpisodeAsync(
            uuid: "episode-uuid",
            using: suggestedEpisodePlayer
        )

        XCTAssertEqual(started, .success)
        XCTAssertEqual(suggestedEpisodePlayer.startedEpisodeUUIDs, ["episode-uuid"])
    }

    @MainActor
    func testPlaySuggestedReportsPlaybackStartupFailure() async {
        let suggestedEpisodePlayer = RecordingFixedSiriShortcutSuggestedEpisodePlayer(playbackStarted: false)

        let started = await SiriShortcutsManager.shared.playRecommendedEpisodeAsync(
            uuid: "episode-uuid",
            using: suggestedEpisodePlayer
        )

        XCTAssertEqual(started, .playbackFailed)
        XCTAssertEqual(suggestedEpisodePlayer.startedEpisodeUUIDs, ["episode-uuid"])
    }

    @MainActor
    func testPlaySuggestedDoesNotFetchAfterPlaybackStartupFailure() async {
        let suggestedEpisodePlayer = RecordingFixedSiriShortcutSuggestedEpisodePlayer(results: [.playbackFailed])
        var fetchedPodcastUUIDs: [String] = []

        let result = await SiriShortcutsManager.shared.playSuggestedEpisode(
            episodeUuid: "episode-uuid",
            podcastUuid: "podcast-uuid",
            using: suggestedEpisodePlayer,
            fetchPodcast: { podcastUuid in
                fetchedPodcastUUIDs.append(podcastUuid)
                return true
            }
        )

        XCTAssertEqual(result, .playbackFailed)
        XCTAssertEqual(suggestedEpisodePlayer.startedEpisodeUUIDs, ["episode-uuid"])
        XCTAssertTrue(fetchedPodcastUUIDs.isEmpty)
    }

    @MainActor
    func testPlaySuggestedFetchesAndRetriesOnlyWhenEpisodeIsMissing() async {
        let suggestedEpisodePlayer = RecordingFixedSiriShortcutSuggestedEpisodePlayer(results: [.notFound, .success])
        var fetchedPodcastUUIDs: [String] = []

        let result = await SiriShortcutsManager.shared.playSuggestedEpisode(
            episodeUuid: "episode-uuid",
            podcastUuid: "podcast-uuid",
            using: suggestedEpisodePlayer,
            fetchPodcast: { podcastUuid in
                fetchedPodcastUUIDs.append(podcastUuid)
                return true
            }
        )

        XCTAssertEqual(result, .success)
        XCTAssertEqual(suggestedEpisodePlayer.startedEpisodeUUIDs, ["episode-uuid", "episode-uuid"])
        XCTAssertEqual(fetchedPodcastUUIDs, ["podcast-uuid"])
    }

    @MainActor
    func testNextChapterPerformsNextChapterAction() async throws {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        try await NextChapterIntent().perform(using: performer)

        XCTAssertEqual(performer.performedActions, [.nextChapter])
    }

    @MainActor
    func testNextChapterReportsUnavailableAction() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .unavailable)

        do {
            try await NextChapterIntent().perform(using: performer)
            XCTFail("Expected Next Chapter to report an unavailable action")
        } catch {
            XCTAssertEqual(error as? NextChapterIntentError, .unavailable)
        }
        XCTAssertEqual(performer.performedActions, [.nextChapter])
    }

    @MainActor
    func testNextChapterWaitsForSeekAndPlayback() async {
        let chapterPlayer = RecordingFixedSiriShortcutNextChapterPlayer(playbackStarted: true)

        let started = await SiriShortcutsManager.shared.skipToNextChapter(using: chapterPlayer)

        XCTAssertEqual(started, .success)
        XCTAssertEqual(chapterPlayer.startNextChapterCallCount, 1)
    }

    @MainActor
    func testNextChapterReportsSeekOrPlaybackFailure() async {
        let chapterPlayer = RecordingFixedSiriShortcutNextChapterPlayer(playbackStarted: false)

        let started = await SiriShortcutsManager.shared.skipToNextChapter(using: chapterPlayer)

        XCTAssertEqual(started, .unavailable)
        XCTAssertEqual(chapterPlayer.startNextChapterCallCount, 1)
    }

    @MainActor
    func testPreviousChapterPerformsPreviousChapterAction() async throws {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        try await PreviousChapterIntent().perform(using: performer)

        XCTAssertEqual(performer.performedActions, [.previousChapter])
    }

    @MainActor
    func testPreviousChapterReportsUnavailableAction() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .unavailable)

        do {
            try await PreviousChapterIntent().perform(using: performer)
            XCTFail("Expected Previous Chapter to report an unavailable action")
        } catch {
            XCTAssertEqual(error as? PreviousChapterIntentError, .unavailable)
        }
        XCTAssertEqual(performer.performedActions, [.previousChapter])
    }

    @MainActor
    func testPreviousChapterWaitsForSeekAndPlayback() async {
        let chapterPlayer = RecordingFixedSiriShortcutPreviousChapterPlayer(playbackStarted: true)

        let started = await SiriShortcutsManager.shared.skipToPreviousChapter(using: chapterPlayer)

        XCTAssertEqual(started, .success)
        XCTAssertEqual(chapterPlayer.startPreviousChapterCallCount, 1)
    }

    @MainActor
    func testPreviousChapterReportsSeekOrPlaybackFailure() async {
        let chapterPlayer = RecordingFixedSiriShortcutPreviousChapterPlayer(playbackStarted: false)

        let started = await SiriShortcutsManager.shared.skipToPreviousChapter(using: chapterPlayer)

        XCTAssertEqual(started, .unavailable)
        XCTAssertEqual(chapterPlayer.startPreviousChapterCallCount, 1)
    }

    @MainActor
    func testMarkAsPlayedPerformsMarkAsPlayedAction() async throws {
        let performer = RecordingFixedSiriShortcutActionPerformer()

        try await MarkAsPlayedIntent().perform(using: performer)

        XCTAssertEqual(performer.performedActions, [.markAsPlayed])
    }

    @MainActor
    func testMarkAsPlayedFailsWhenThereIsNoCurrentEpisode() async {
        let performer = RecordingFixedSiriShortcutActionPerformer(result: .unavailable)

        do {
            try await MarkAsPlayedIntent().perform(using: performer)
            XCTFail("Expected Mark as Played to fail")
        } catch {
            XCTAssertEqual(error as? MarkAsPlayedIntentError, .noEpisode)
        }
        XCTAssertEqual(performer.performedActions, [.markAsPlayed])
    }
}

@MainActor
private final class RecordingFixedSiriShortcutActionPerformer: FixedSiriShortcutActionPerforming {
    private(set) var performedActions: [FixedSiriShortcutAction] = []
    private let result: FixedSiriShortcutActionResult

    init(result: FixedSiriShortcutActionResult = .success) {
        self.result = result
    }

    func perform(_ action: FixedSiriShortcutAction) async -> FixedSiriShortcutActionResult {
        performedActions.append(action)
        return result
    }
}

@MainActor
private final class RecordingFixedSiriShortcutPlaybackStarter: FixedSiriShortcutPlaybackStarting {
    let hasCurrentEpisode: Bool
    private let playbackStarted: Bool
    private(set) var startPlaybackCallCount = 0

    init(hasCurrentEpisode: Bool = true, playbackStarted: Bool = false) {
        self.hasCurrentEpisode = hasCurrentEpisode
        self.playbackStarted = playbackStarted
    }

    func startPlayback() async -> FixedSiriShortcutActionResult {
        startPlaybackCallCount += 1
        return playbackStarted ? .success : .playbackFailed
    }
}

@MainActor
private final class RecordingFixedSiriShortcutPlaybackPauser: FixedSiriShortcutPlaybackPausing {
    let isPlaying: Bool
    private(set) var pauseCallCount = 0

    init(isPlaying: Bool) {
        self.isPlaying = isPlaying
    }

    func pause(userInitiated: Bool) {
        pauseCallCount += 1
    }
}

@MainActor
private final class RecordingFixedSiriShortcutUpNextPlayer: FixedSiriShortcutUpNextPlaying {
    private let playbackStarted: Bool
    private(set) var startNextEpisodeCallCount = 0

    init(playbackStarted: Bool) {
        self.playbackStarted = playbackStarted
    }

    func startNextEpisode() async -> FixedSiriShortcutActionResult {
        startNextEpisodeCallCount += 1
        return playbackStarted ? .success : .playbackFailed
    }
}

@MainActor
private final class RecordingFixedSiriShortcutSuggestedEpisodePlayer: FixedSiriShortcutSuggestedEpisodePlaying {
    private var results: [FixedSiriShortcutSuggestedEpisodePlaybackResult]
    private(set) var startedEpisodeUUIDs: [String] = []

    init(playbackStarted: Bool) {
        results = [playbackStarted ? .success : .playbackFailed]
    }

    init(results: [FixedSiriShortcutSuggestedEpisodePlaybackResult]) {
        self.results = results
    }

    func startSuggestedEpisode(uuid: String) async -> FixedSiriShortcutSuggestedEpisodePlaybackResult {
        startedEpisodeUUIDs.append(uuid)
        return results.isEmpty ? .notFound : results.removeFirst()
    }
}

@MainActor
private final class RecordingFixedSiriShortcutNextChapterPlayer: FixedSiriShortcutNextChapterPlaying {
    private let playbackStarted: Bool
    private(set) var startNextChapterCallCount = 0

    init(playbackStarted: Bool) {
        self.playbackStarted = playbackStarted
    }

    func startNextChapter() async -> FixedSiriShortcutActionResult {
        startNextChapterCallCount += 1
        return playbackStarted ? .success : .unavailable
    }
}

@MainActor
private final class RecordingFixedSiriShortcutPreviousChapterPlayer: FixedSiriShortcutPreviousChapterPlaying {
    private let playbackStarted: Bool
    private(set) var startPreviousChapterCallCount = 0

    init(playbackStarted: Bool) {
        self.playbackStarted = playbackStarted
    }

    func startPreviousChapter() async -> FixedSiriShortcutActionResult {
        startPreviousChapterCallCount += 1
        return playbackStarted ? .success : .unavailable
    }
}
