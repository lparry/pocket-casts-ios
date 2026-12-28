@testable import PocketCastsDataModel
@testable import PocketCastsServer
import PocketCastsUtils
import GRDB
import XCTest

final class AutoAddPauseTests: XCTestCase {
    private let podcastUuid = "auto-add-pause-\(UUID().uuidString)"
    private let otherPodcastUuid = "auto-add-pause-other-\(UUID().uuidString)"
    private let day: TimeInterval = 24 * 60 * 60
    private var originalDataManager: DataManager!
    private var dataManager: DataManager!

    override func setUpWithError() throws {
        try super.setUpWithError()

        originalDataManager = DataManager.shared
        let dbPath = NSTemporaryDirectory().appending("\(UUID().uuidString).sqlite")
        dataManager = DataManager(dbQueue: GRDBQueue(dbPool: try DatabasePool(path: dbPath)))
        DataManager.shared = dataManager
    }

    override func tearDownWithError() throws {
        ServerSettings.setAutoAddPausedUntil(nil, podcastUuid: podcastUuid)
        ServerSettings.setAutoAddPausedUntil(nil, podcastUuid: otherPodcastUuid)
        DataManager.shared = originalDataManager
        dataManager = nil
        originalDataManager = nil

        try super.tearDownWithError()
    }

    // MARK: - The setting

    func testIsNotPausedByDefault() {
        XCTAssertNil(ServerSettings.autoAddPausedUntil(podcastUuid: podcastUuid))
        XCTAssertFalse(ServerSettings.isAutoAddPaused(podcastUuid: podcastUuid, episodePublished: Date()))
    }

    func testPausedUntilIsNilOnceTheDateArrives() {
        let end = Date()
        ServerSettings.setAutoAddPausedUntil(end, podcastUuid: podcastUuid)

        XCTAssertEqual(ServerSettings.autoAddPausedUntil(podcastUuid: podcastUuid, now: end - 1), end)
        XCTAssertNil(ServerSettings.autoAddPausedUntil(podcastUuid: podcastUuid, now: end))
    }

    func testEveryEpisodeIsSkippedDuringThePause() {
        let now = Date()
        ServerSettings.setAutoAddPausedUntil(now + day, podcastUuid: podcastUuid)

        for published in [now - day, now, now + 2 * day, nil] {
            XCTAssertTrue(ServerSettings.isAutoAddPaused(podcastUuid: podcastUuid, episodePublished: published, now: now))
        }
    }

    func testOnlyEpisodesPublishedBeforeTheEndAreSkippedAfterThePause() {
        let end = Date()
        ServerSettings.setAutoAddPausedUntil(end, podcastUuid: podcastUuid)
        let now = end + day

        XCTAssertTrue(ServerSettings.isAutoAddPaused(podcastUuid: podcastUuid, episodePublished: end - 1, now: now))
        XCTAssertFalse(ServerSettings.isAutoAddPaused(podcastUuid: podcastUuid, episodePublished: end, now: now))
        XCTAssertFalse(ServerSettings.isAutoAddPaused(podcastUuid: podcastUuid, episodePublished: nil, now: now))
    }

    func testEndingThePauseEarly() {
        ServerSettings.setAutoAddPausedUntil(Date() + day, podcastUuid: podcastUuid)
        ServerSettings.setAutoAddPausedUntil(nil, podcastUuid: podcastUuid)

        XCTAssertNil(ServerSettings.autoAddPausedUntil(podcastUuid: podcastUuid))
        XCTAssertFalse(ServerSettings.isAutoAddPaused(podcastUuid: podcastUuid, episodePublished: Date()))
    }

    // MARK: - Refreshing

    func testRefreshOnlySkipsThePausedPodcast() throws {
        addPodcast(uuid: podcastUuid)
        addPodcast(uuid: otherPodcastUuid)
        ServerSettings.setAutoAddPausedUntil(Date() + day, podcastUuid: podcastUuid)

        try refresh([podcastUuid: ["repeat": Date()], otherPodcastUuid: ["other": Date()]])

        XCTAssertNotNil(dataManager.findEpisode(uuid: "repeat"))
        XCTAssertEqual(dataManager.autoAddCandidates.candidates().map(\.episodeUuid), ["other"])
    }

    func testFirstRefreshAfterThePauseSkipsTheEpisodesPublishedDuringIt() throws {
        addPodcast(uuid: podcastUuid)
        ServerSettings.setAutoAddPausedUntil(Date() - day, podcastUuid: podcastUuid)

        try refresh([podcastUuid: ["repeat": Date() - 2 * day, "new": Date() - 60]])

        XCTAssertNotNil(dataManager.findEpisode(uuid: "repeat"))
        XCTAssertEqual(dataManager.autoAddCandidates.candidates().map(\.episodeUuid), ["new"])
    }

    private func addPodcast(uuid: String) {
        let podcast = Podcast()
        podcast.uuid = uuid
        podcast.subscribed = 1
        podcast.addedDate = Date()
        podcast.setAutoAddToUpNext(setting: .addLast)
        dataManager.save(podcast: podcast)
    }

    private func refresh(_ episodes: [String: [String: Date]]) throws {
        let updates = episodes.mapValues { episodes in
            episodes.map { ["uuid": $0.key, "title": $0.key, "publishedAt": DateFormatHelper.shared.jsonFormat($0.value)] }
        }
        let json = try JSONSerialization.data(withJSONObject: ["status": "ok", "result": ["podcast_updates": updates]])
        let result = try XCTUnwrap(ServerHelper.decodeRefreshResponse(from: json).result)
        XCTAssertEqual(RefreshOperation(result: result, completionHandler: nil).performRefresh(), .successNewData)
    }
}
