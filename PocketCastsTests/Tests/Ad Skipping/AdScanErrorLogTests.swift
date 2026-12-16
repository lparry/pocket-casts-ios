import Foundation
import PocketCastsDataModel
import XCTest
@testable import podcasts

final class AdScanErrorLogTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testKeepsEveryErrorAcrossLaunches() {
        let first = Date(timeIntervalSinceReferenceDate: 1000)
        let second = Date(timeIntervalSinceReferenceDate: 2000)
        let log = AdScanErrorLog(directory: directory)
        log.record(.transcribing, message: "Not enough memory", for: "episode", at: first)
        log.record(.findingAds, message: "Rate limited", for: "episode", at: second)

        let expected = [AdScanError(step: .transcribing, message: "Not enough memory", lastAt: first),
                        AdScanError(step: .findingAds, message: "Rate limited", lastAt: second)]
        XCTAssertEqual(log.errors(for: "episode"), expected)
        XCTAssertEqual(AdScanErrorLog(directory: directory).errors(for: "episode"), expected)
        XCTAssertEqual(log.errors(for: "other"), [])
    }

    func testCountsTheSameErrorAgainOnTheLastOne() {
        let log = AdScanErrorLog(directory: directory)
        log.record(.findingAds, message: "No network", for: "episode", at: Date(timeIntervalSinceReferenceDate: 1000))
        log.record(.findingAds, message: "No network", for: "episode", at: Date(timeIntervalSinceReferenceDate: 2000))

        XCTAssertEqual(log.errors(for: "episode"), [AdScanError(step: .findingAds, message: "No network", lastAt: Date(timeIntervalSinceReferenceDate: 2000), count: 2)])

        // A different error in between starts a new one
        log.record(.earlyScan, message: "No network", for: "episode")
        log.record(.findingAds, message: "No network", for: "episode")
        XCTAssertEqual(log.errors(for: "episode").map(\.step), [.findingAds, .earlyScan, .findingAds])
    }

    func testRemovesErrorsWithTheEpisodesOtherData() {
        let log = AdScanErrorLog(directory: directory)
        log.record(.transcribing, message: "Failed", for: "kept")
        log.record(.transcribing, message: "Failed", for: "deleted")

        XCTAssertEqual(log.episodeUuids(), ["kept", "deleted"])
        log.removeAll(except: ["kept"])

        XCTAssertEqual(log.episodeUuids(), ["kept"])
        XCTAssertEqual(log.errors(for: "deleted"), [])
        XCTAssertEqual(AdScanErrorLog(directory: directory).errors(for: "deleted"), [])
    }

    func testDescribesWhichStepFailedAndHowOften() {
        let now = Date(timeIntervalSinceReferenceDate: 10000)
        let once = AdScanError(step: .transcribing, message: "Failed", lastAt: now.addingTimeInterval(-300))
        XCTAssertTrue(AdZappingDetails.errorDescription(once, now: now).hasPrefix(L10n.adZappingErrorStepTranscribing))
        XCTAssertFalse(AdZappingDetails.errorDescription(once, now: now).contains(L10n.adZappingErrorRepeated(1)))

        let repeated = AdScanError(step: .findingAds, message: "Failed", lastAt: now, count: 3)
        XCTAssertTrue(AdZappingDetails.errorDescription(repeated, now: now).hasPrefix(L10n.adZappingErrorStepFindingAds))
        XCTAssertTrue(AdZappingDetails.errorDescription(repeated, now: now).hasSuffix(L10n.adZappingErrorRepeated(3.localized())))
    }
}
