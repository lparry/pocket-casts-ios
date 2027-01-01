@testable import podcasts
@testable import PocketCastsServer
import PocketCastsDataModel
import PocketCastsUtils
import XCTest

@MainActor
final class ReplayMarkTests: XCTestCase {
    // MARK: - Mark

    func testOnlyReplaysAreMarkedInTheList() throws {
        let replay = makeEpisode(), new = makeEpisode()
        RepeatEpisodeStore.shared.save(isRepeat: true, episodeUuid: replay.uuid)
        RepeatEpisodeStore.shared.save(isRepeat: false, episodeUuid: new.uuid)

        let cell = try XCTUnwrap(UINib(nibName: "EpisodeCell", bundle: Bundle(for: EpisodeCell.self)).instantiate(withOwner: nil).first as? EpisodeCell)
        cell.hidesArtwork = true

        cell.populateFrom(episode: replay, tintColor: .red)
        XCTAssertTrue(try XCTUnwrap(cell.dayName.text).hasSuffix(" • REPLAY"))
        XCTAssertTrue(try XCTUnwrap(cell.accessibilityLabel).contains("REPLAY"))

        // Cells are reused
        cell.populateFrom(episode: new, tintColor: .red)
        XCTAssertFalse(try XCTUnwrap(cell.dayName.text).contains("REPLAY"))
    }

    func testReplaysAreMarkedInUpNext() throws {
        let episode = makeEpisode()
        let row = PlayerCell(frame: CGRect(x: 0, y: 0, width: 390, height: 80))
        let nowPlaying = UpNextNowPlayingCell(frame: CGRect(x: 0, y: 0, width: 390, height: 80))
        row.populateFrom(episode: episode)
        nowPlaying.populateFrom(episode: episode)
        XCTAssertFalse(try XCTUnwrap(row.dayName.text).contains("REPLAY"))
        XCTAssertFalse(try XCTUnwrap(nowPlaying.dateLabel.text).contains("REPLAY"))

        RepeatEpisodeStore.shared.save(isRepeat: true, episodeUuid: episode.uuid)
        row.populateFrom(episode: episode)
        nowPlaying.populateFrom(episode: episode)

        XCTAssertTrue(try XCTUnwrap(row.dayName.text).hasSuffix(" • REPLAY"))
        XCTAssertTrue(try XCTUnwrap(row.accessibilityLabel).contains("REPLAY"))
        XCTAssertTrue(try XCTUnwrap(nowPlaying.dateLabel.text).hasSuffix(" • REPLAY"))
    }

    func testUpNextShowsASpinnerUntilAnEpisodeIsChecked() throws {
        let row = PlayerCell(frame: CGRect(x: 0, y: 0, width: 390, height: 80))
        let nowPlaying = UpNextNowPlayingCell(frame: CGRect(x: 0, y: 0, width: 390, height: 80))

        for isRepeat in [false, true] {
            let episode = makeEpisode()
            row.populateFrom(episode: episode)
            nowPlaying.populateFrom(episode: episode)
            XCTAssertTrue(row.replayCheckSpinner.isAnimating)
            XCTAssertTrue(nowPlaying.replayCheckSpinner.isAnimating)
            XCTAssertTrue(try XCTUnwrap(row.accessibilityLabel).contains(L10n.accessibilityCheckingForReplay))

            RepeatEpisodeStore.shared.save(isRepeat: isRepeat, episodeUuid: episode.uuid)
            NotificationCenter.default.post(name: ReplayFinder.checkFinished, object: episode.uuid)
            XCTAssertFalse(row.replayCheckSpinner.isAnimating)
            XCTAssertFalse(try XCTUnwrap(row.accessibilityLabel).contains(L10n.accessibilityCheckingForReplay))

            nowPlaying.populateFrom(episode: episode)
            XCTAssertFalse(nowPlaying.replayCheckSpinner.isAnimating)
        }

        let file = UserEpisode()
        file.uuid = UUID().uuidString
        row.populateFrom(episode: file)
        XCTAssertFalse(row.replayCheckSpinner.isAnimating)
    }

    func testTheReasonIsShownBelowTheMessage() throws {
        let episode = makeEpisode()
        let message = UIView(), below = UIView()
        let stackView = UIStackView(arrangedSubviews: [message, below])

        ReplayReasonView.update(below: message, episode: episode, themeOverride: nil)
        XCTAssertEqual(stackView.arrangedSubviews, [message, below])

        RepeatEpisodeStore.shared.save(isRepeat: true, reason: RepeatReason(sentences: ["An encore."]), episodeUuid: episode.uuid)
        for _ in 1...2 {
            ReplayReasonView.update(below: message, episode: episode, themeOverride: nil)
        }
        XCTAssertEqual(stackView.arrangedSubviews.count, 3)
        let reasonView = try XCTUnwrap(stackView.arrangedSubviews[1] as? ReplayReasonView)
        XCTAssertEqual(reasonView.details.text, "“An encore.”")

        let earlier = Date(timeIntervalSince1970: 1_535_328_000)
        RepeatEpisodeStore.shared.save(isRepeat: true, reason: RepeatReason(sentences: [], earlierRelease: earlier), episodeUuid: episode.uuid)
        ReplayReasonView.update(below: message, episode: episode, themeOverride: nil)
        XCTAssertEqual(reasonView.details.text, L10n.episodeReplayReasonSimilarEpisode(DateFormatHelper.shared.longLocalizedFormat(earlier)))

        RepeatEpisodeStore.shared.save(isRepeat: true, reason: RepeatReason(sentences: [], earlierRelease: earlier, podcast: "The Populist"), episodeUuid: episode.uuid)
        ReplayReasonView.update(below: message, episode: episode, themeOverride: nil)
        XCTAssertEqual(reasonView.details.text, L10n.episodeReplayReasonOtherPodcast("The Populist", DateFormatHelper.shared.longLocalizedFormat(earlier)))

        RepeatEpisodeStore.shared.save(isRepeat: true, reason: RepeatReason(sentences: ["An oldie."], model: "a/model"), episodeUuid: episode.uuid)
        ReplayReasonView.update(below: message, episode: episode, themeOverride: nil)
        XCTAssertEqual(reasonView.details.text, L10n.episodeReplayReasonModel("a/model") + "\n“An oldie.”")

        RepeatEpisodeStore.shared.save(isRepeat: false, episodeUuid: episode.uuid)
        ReplayReasonView.update(below: message, episode: episode, themeOverride: nil)
        XCTAssertEqual(stackView.arrangedSubviews, [message, below])
    }

    // MARK: - Finder

    func testEachEpisodeOnScreenIsCheckedOnce() async {
        let onScreen = makeEpisode(), scrolledAway = makeEpisode()
        let done = expectation(description: "checked")
        var checked: [String] = []
        let finder = ReplayFinder(checker: { episode in
            checked.append(episode.uuid)
            if checked.count == 2 { done.fulfill() }
            return .isNew
        })
        let last = makeEpisode()

        finder.check(onScreen) { true }
        finder.check(scrolledAway) { false }
        finder.check(onScreen) { true }
        finder.check(last) { true }

        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(checked, [onScreen.uuid, last.uuid])
    }

    func testAnEpisodeThatCantBeCheckedYetIsCheckedAgain() async {
        let episode = makeEpisode()
        var results: [RepeatCheckResult] = [.tryLater, .isNew]
        let finder = ReplayFinder(checker: { _ in results.removeFirst() })

        for remaining in [1, 0, 0] {
            XCTAssertEqual(finder.isUnchecked(episode), !results.isEmpty)
            finder.check(episode) { true }
            try? await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(results.count, remaining)
        }
        XCTAssertFalse(finder.isUnchecked(episode))
    }

    private func makeEpisode() -> Episode {
        let episode = Episode()
        episode.uuid = UUID().uuidString
        episode.title = "Episode"
        episode.publishedDate = Date()
        return episode
    }
}
