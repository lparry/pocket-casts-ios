import XCTest
@testable import PocketCastsServer

final class RecommendEpisodesTaskTests: XCTestCase {
    func testTokenAcquisitionFailureCompletesWithNil() {
        let task = RecommendEpisodesTask()
        let completion = expectation(description: "Recommendation completes")

        task.completion = { episode in
            XCTAssertNil(episode)
            completion.fulfill()
        }

        task.apiTokenAcquisitionFailed()

        wait(for: [completion], timeout: 1)
    }

    func testCancellationCompletesOnlyOnce() {
        let task = RecommendEpisodesTask()
        let completion = expectation(description: "Recommendation completes once")
        completion.expectedFulfillmentCount = 1
        completion.assertForOverFulfill = true

        task.completion = { episode in
            XCTAssertNil(episode)
            completion.fulfill()
        }

        task.cancel()
        task.apiTokenAcquisitionFailed()

        wait(for: [completion], timeout: 1)
    }
}
