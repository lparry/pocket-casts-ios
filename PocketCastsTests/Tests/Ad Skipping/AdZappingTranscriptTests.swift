import Foundation
import PocketCastsDataModel
import XCTest
@testable import podcasts

final class AdZappingTranscriptViewTests: XCTestCase {
    func testShowsEachLineWithWhenItStarts() {
        let segments = [
            TranscriptSegment(start: 0, end: 4, text: "Welcome to the show."),
            TranscriptSegment(start: 65, end: 70, text: "  Thanks for having me. "),
            TranscriptSegment(start: 3725, end: 3730, text: "That's all for today.")
        ]

        let lines = AdZappingTranscriptView.lines(from: segments)

        XCTAssertEqual(lines.map(\.text), ["Welcome to the show.", "Thanks for having me.", "That's all for today."])
        XCTAssertEqual(lines.map(\.time), ["00:00", "01:05", "1:02:05"])
    }

    func testLeavesOutLinesWithNoWords() {
        let segments = [
            TranscriptSegment(start: 0, end: 4, text: "Hello."),
            TranscriptSegment(start: 4, end: 8, text: " "),
            TranscriptSegment(start: 8, end: 12, text: "Goodbye.")
        ]

        let lines = AdZappingTranscriptView.lines(from: segments)

        XCTAssertEqual(lines.map(\.text), ["Hello.", "Goodbye."])
        XCTAssertEqual(Set(lines.map(\.id)).count, 2, "Each line has its own id")
    }
}

final class AdZappingViewableTranscriptTests: XCTestCase {
    private var directory: URL!

    private let transcript = [TranscriptSegment(start: 0, end: 1, text: "Hello there.")]

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: "AdSkippingUnscannedPodcasts")
        UserDefaults.standard.removeObject(forKey: "AdSkippingUntranscribedPodcasts")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "AdSkippingUnscannedPodcasts")
        UserDefaults.standard.removeObject(forKey: "AdSkippingUntranscribedPodcasts")
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testReadsTheLatestTranscriptWhateverFileItWasMadeFrom() throws {
        let store = TranscriptStore(directory: directory.appendingPathComponent("Transcripts"))
        XCTAssertNil(store.latestTranscript(for: "episode"))

        try store.save(transcript, for: "episode", audioFileSize: 100, audioDuration: 1)

        XCTAssertEqual(store.latestTranscript(for: "episode"), transcript)
        XCTAssertNil(store.latestTranscript(for: "other"))
    }

    @MainActor
    func testShowsTheTranscriptOfARemovedDownload() async throws {
        let transcriptStore = TranscriptStore(directory: directory.appendingPathComponent("Transcripts"))
        let manager = AdSkippingManager(store: AdSpanStore(directory: directory.appendingPathComponent("Analyses")),
                                        transcriptStore: transcriptStore,
                                        retention: AdDataRetention(directory: directory.appendingPathComponent("Retention")))
        let episode = Episode()
        episode.uuid = "episode"
        episode.podcastUuid = "podcast"
        XCTAssertFalse(manager.hasViewableTranscript(for: episode))
        let missing = await manager.viewableTranscript(for: episode)
        XCTAssertNil(missing)

        try transcriptStore.save(transcript, for: "episode", audioFileSize: 100, audioDuration: 1)

        XCTAssertTrue(manager.hasViewableTranscript(for: episode))
        let viewable = await manager.viewableTranscript(for: episode)
        XCTAssertEqual(viewable, transcript)
    }

    @MainActor
    func testSaysHowTranscribingWentWhenAdsArentFound() throws {
        let transcriptStore = TranscriptStore(directory: directory.appendingPathComponent("Transcripts"))
        let manager = AdSkippingManager(store: AdSpanStore(directory: directory.appendingPathComponent("Analyses")),
                                        transcriptStore: transcriptStore,
                                        retention: AdDataRetention(directory: directory.appendingPathComponent("Retention")))
        let episode = Episode()
        episode.uuid = "episode"
        episode.podcastUuid = "podcast"
        manager.setFindingAds(false, podcastUuid: "podcast")

        XCTAssertEqual(AdZappingDetails.status(for: episode, analysis: nil, manager: manager, isDownloaded: true), L10n.adSkippingStatusNotTranscribed)
        XCTAssertEqual(AdZappingDetails.status(for: episode, analysis: nil, manager: manager, isDownloaded: false), L10n.adSkippingStatusNotDownloaded)

        try transcriptStore.save(transcript, for: "episode", audioFileSize: 100, audioDuration: 1)
        XCTAssertEqual(AdZappingDetails.status(for: episode, analysis: nil, manager: manager), L10n.adSkippingStatusTranscribed)

        manager.setTranscribing(false, podcastUuid: "podcast")
        XCTAssertEqual(AdZappingDetails.status(for: episode, analysis: nil, manager: manager), L10n.adSkippingStatusOffForPodcast)
    }
}
