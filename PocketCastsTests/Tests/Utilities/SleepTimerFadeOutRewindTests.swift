import XCTest
@testable import podcasts

final class SleepTimerFadeOutRewindTests: XCTestCase {
    private let faded = SleepTimerFadeOutRewind.Rewind(episodeUuid: "episode", fadeStartedAt: 600, pausedAt: 607.5)

    func testGoesBackToWhereTheFadeStarted() {
        XCTAssertEqual(SleepTimerFadeOutRewind.positionToResumeFrom(after: faded, episodeUuid: "episode", position: 607.5), 600)
    }

    func testCarriesOnIfTheListenerHasMovedSince() {
        // Seeked or skipped
        XCTAssertNil(SleepTimerFadeOutRewind.positionToResumeFrom(after: faded, episodeUuid: "episode", position: 637.5))
        XCTAssertNil(SleepTimerFadeOutRewind.positionToResumeFrom(after: faded, episodeUuid: "episode", position: 590))
        // Playing something else
        XCTAssertNil(SleepTimerFadeOutRewind.positionToResumeFrom(after: faded, episodeUuid: "other", position: 607.5))
    }

    func testCarriesOnIfTheSleepTimerDidntPause() {
        // Cancelled during the fade, so it never paused
        let unfinished = SleepTimerFadeOutRewind.Rewind(episodeUuid: "episode", fadeStartedAt: 600, pausedAt: nil)
        XCTAssertNil(SleepTimerFadeOutRewind.positionToResumeFrom(after: unfinished, episodeUuid: "episode", position: 607.5))
        XCTAssertNil(SleepTimerFadeOutRewind.positionToResumeFrom(after: nil, episodeUuid: "episode", position: 607.5))
    }

    func testRemembersTheFadeOnlyUntilTheNextPlay() {
        let rewind = SleepTimerFadeOutRewind()
        rewind.fadeStarted(episodeUuid: "episode", at: 600)
        rewind.paused(episodeUuid: "episode", at: 607.5)

        XCTAssertEqual(rewind.positionToResumeFrom(episodeUuid: "episode", position: 607.5), 600)
        XCTAssertNil(rewind.positionToResumeFrom(episodeUuid: "episode", position: 607.5))
    }

    func testIgnoresAPauseOnAnotherEpisode() {
        let rewind = SleepTimerFadeOutRewind()
        rewind.fadeStarted(episodeUuid: "episode", at: 600)
        rewind.paused(episodeUuid: "other", at: 607.5)

        XCTAssertNil(rewind.positionToResumeFrom(episodeUuid: "episode", position: 607.5))
    }
}
