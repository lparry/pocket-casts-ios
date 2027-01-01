import Foundation
import PocketCastsDataModel
import XCTest
@testable import podcasts

final class OpenRouterAdClassifierTests: XCTestCase {
    private let transcript = [
        TranscriptSegment(start: 0, end: 4.5, text: "Welcome back to the show."),
        TranscriptSegment(start: 4.5, end: 30, text: "This episode is brought to you by Acme."),
        TranscriptSegment(start: 30, end: 40, text: "Now, where were we?")
    ]

    private let context = AdClassificationContext(podcastTitle: "The Show", episodeTitle: "Episode 1", duration: 100)

    override func tearDown() {
        OpenRouterURLProtocol.requestHandler = nil
        super.tearDown()
    }

    func testSendsTranscriptToOpenRouterAndParsesSpans() async throws {
        var receivedRequest: URLRequest?
        var receivedBody: [String: Any]?
        OpenRouterURLProtocol.requestHandler = { request in
            receivedRequest = request
            receivedBody = try JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any]
            return Self.success(ads: [
                ["start": 4.5, "end": 30, "kind": "host_read", "sponsor": "Acme"]
            ])
        }

        let spans = try await makeClassifier().adSpans(in: transcript, context: context)

        XCTAssertEqual(spans, [AdSpan(start: 4.5, end: 30, kind: .hostRead, sponsor: "Acme")])

        let request = try XCTUnwrap(receivedRequest)
        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "HTTP-Referer"), "https://pocket-casts-ad-zapping.example.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-OpenRouter-Title"), "Pocket Casts Ad Zapping")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-OpenRouter-App-Visibility"), "hidden")

        let body = try XCTUnwrap(receivedBody)
        XCTAssertEqual(body["model"] as? String, "test/model")
        let responseFormat = try XCTUnwrap(body["response_format"] as? [String: Any])
        XCTAssertEqual(responseFormat["type"] as? String, "json_schema")
        XCTAssertEqual((responseFormat["json_schema"] as? [String: Any])?["strict"] as? Bool, true)

        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user"])
        let prompt = try XCTUnwrap(messages.last?["content"] as? String)
        XCTAssertTrue(prompt.contains("Podcast: The Show"))
        XCTAssertTrue(prompt.contains("[4.5-30.0] This episode is brought to you by Acme."))
    }

    func testAsksForEveryBoundaryWordInOneRequest() async throws {
        var requestCount = 0
        var receivedBody: [String: Any]?
        OpenRouterURLProtocol.requestHandler = { request in
            requestCount += 1
            receivedBody = try JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any]
            return Self.success(content: #"{"edges": [{"id": 1, "word_index": 0}, {"id": 0, "word_index": 1}, {"id": 7, "word_index": 0}]}"#)
        }
        let ad = AdSpan(start: 79.3, end: 107.7, kind: .inserted, sponsor: "Bank")
        let requests = [
            AdBoundaryRequest(edge: .start, ad: ad, words: [TimedWord(start: 76.3, end: 77, text: "courtroom."), TimedWord(start: 79.32, end: 79.62, text: "Your")], context: context),
            AdBoundaryRequest(edge: .end, ad: ad, words: [TimedWord(start: 107, end: 107.7, text: "Australia.")], context: context),
            AdBoundaryRequest(edge: .start, ad: ad, words: [TimedWord(start: 110.3, end: 110.6, text: "Full")], context: context)
        ]

        let indices = try await makeClassifier().boundaryWordIndices(for: requests)

        // Answers are matched by id, and an edge without an answer is nil
        XCTAssertEqual(indices, [1, 0, nil])
        XCTAssertEqual(requestCount, 1)
        let prompt = try XCTUnwrap((receivedBody?["messages"] as? [[String: Any]])?.last?["content"] as? String)
        XCTAssertTrue(prompt.contains("<edge id=\"0\">\nWhich word starts this ad?"))
        XCTAssertTrue(prompt.contains("1 [79.32] Your"))
        XCTAssertTrue(prompt.contains("<edge id=\"1\">\nWhich word ends this ad?"))
    }

    func testCleansUpSpans() async throws {
        OpenRouterURLProtocol.requestHandler = { _ in
            Self.success(ads: [
                ["start": 60, "end": 120, "kind": "inserted", "sponsor": ""],
                ["start": 10, "end": 30, "kind": "host_read", "sponsor": "Acme"],
                ["start": 25, "end": 40, "kind": "host_read", "sponsor": "Acme"],
                ["start": 50, "end": 51, "kind": "self_promo", "sponsor": ""]
            ])
        }

        let spans = try await makeClassifier().adSpans(in: transcript, context: context)

        // The short one is only judged once its edges are placed
        XCTAssertEqual(spans, [
            AdSpan(start: 10, end: 40, kind: .hostRead, sponsor: "Acme"),
            AdSpan(start: 50, end: 51, kind: .selfPromo, sponsor: nil),
            AdSpan(start: 60, end: 100, kind: .inserted, sponsor: nil)
        ])
    }

    func testThrowsOnHTTPErrors() async {
        OpenRouterURLProtocol.requestHandler = { request in
            let body = #"{"error":{"code":401,"message":"No auth credentials found"}}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        do {
            _ = try await makeClassifier().adSpans(in: transcript, context: context)
            XCTFail("Expected the request to throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "OpenRouter error: No auth credentials found")
            XCTAssertTrue(AdSkippingError.isRetryable(error))
        }
    }

    func testThrowsOnUpstreamErrorsReturnedWithA200() async {
        OpenRouterURLProtocol.requestHandler = { request in
            let body = #"{"error":{"code":502,"message":"Provider returned error"}}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        do {
            _ = try await makeClassifier().adSpans(in: transcript, context: context)
            XCTFail("Expected the request to throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "OpenRouter error: Provider returned error")
            XCTAssertTrue(AdSkippingError.isRetryable(error))
        }
    }

    func testThrowsWhenTheResponseIsCutOff() async {
        OpenRouterURLProtocol.requestHandler = { request in
            let body = #"{"choices":[{"message":{"content":"{\"ads\": ["},"finish_reason":"length"}]}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        do {
            _ = try await makeClassifier().adSpans(in: transcript, context: context)
            XCTFail("Expected the request to throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The model's response was cut off")
            XCTAssertFalse(AdSkippingError.isRetryable(error))
        }
    }

    func testOnlyRetriesStatusCodesThatMayClearUp() {
        for statusCode in [401, 402, 408, 429, 500, 502, 503, 504] {
            XCTAssertTrue(OpenRouterAdClassifier.isRetryable(statusCode: statusCode), "\(statusCode)")
        }
        for statusCode in [400, 403, 404, 413, 422] {
            XCTAssertFalse(OpenRouterAdClassifier.isRetryable(statusCode: statusCode), "\(statusCode)")
        }
    }

    func testTreatsOtherClientErrorsAsAnAnswerThatCantBeUsed() async {
        OpenRouterURLProtocol.requestHandler = { request in
            let body = #"{"error":{"code":404,"message":"No endpoints found that can handle the requested parameters."}}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        do {
            _ = try await makeClassifier().adSpans(in: transcript, context: context)
            XCTFail("Expected the request to throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "OpenRouter error: No endpoints found that can handle the requested parameters.")
            XCTAssertFalse(AdSkippingError.isRetryable(error))
            XCTAssertTrue(AdSkippingError.isPermanent(error))
        }
    }

    func testClassifiesUpstreamErrorsReturnedWithA200ByTheirCode() async {
        OpenRouterURLProtocol.requestHandler = { request in
            let body = #"{"error":{"code":400,"message":"This model's maximum context length is 200000 tokens"}}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        do {
            _ = try await makeClassifier().adSpans(in: transcript, context: context)
            XCTFail("Expected the request to throw")
        } catch {
            XCTAssertFalse(AdSkippingError.isRetryable(error))
            XCTAssertTrue(AdSkippingError.isPermanent(error))
        }
    }

    func testTreatsErrorsWithAnUnreadableCodeAsTemporary() async {
        OpenRouterURLProtocol.requestHandler = { request in
            let body = #"{"error":{"code":"provider_error","message":"Provider returned error"}}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        do {
            _ = try await makeClassifier().adSpans(in: transcript, context: context)
            XCTFail("Expected the request to throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "OpenRouter error: Provider returned error")
            XCTAssertTrue(AdSkippingError.isRetryable(error))
        }
    }

    // MARK: - Helpers

    private func makeClassifier() -> OpenRouterAdClassifier {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OpenRouterURLProtocol.self]
        return OpenRouterAdClassifier(apiKey: "test-key", model: "test/model", session: URLSession(configuration: configuration))
    }

    private static func success(ads: [[String: Any]]) -> (HTTPURLResponse, Data) {
        let output = try! JSONSerialization.data(withJSONObject: ["ads": ads])
        return success(content: String(decoding: output, as: UTF8.self))
    }

    private static func success(content: String) -> (HTTPURLResponse, Data) {
        let body: [String: Any] = [
            "choices": [
                ["message": ["role": "assistant", "content": content], "finish_reason": "stop"]
            ]
        ]
        let response = HTTPURLResponse(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (response, try! JSONSerialization.data(withJSONObject: body))
    }
}

@available(iOS 26, *)
final class FoundationModelsAdClassifierChunkingTests: XCTestCase {
    private let transcript = (0..<10).map { index in
        TranscriptSegment(start: Double(index * 10), end: Double(index * 10 + 10), text: String(repeating: "a", count: 80))
    }

    func testFitsEachChunkInTheBudgetAndOverlapsThem() {
        // Each line is about 93 characters, so three fit in 300
        let chunks = FoundationModelsAdClassifier.chunks(of: transcript, characterBudget: 300, overlap: 1)

        XCTAssertEqual(chunks.map { $0.map(\.start) }, [
            [0, 10, 20],
            [20, 30, 40],
            [40, 50, 60],
            [60, 70, 80],
            [80, 90]
        ])
    }

    func testKeepsTheWholeTranscriptInOneChunkWhenItFits() {
        let chunks = FoundationModelsAdClassifier.chunks(of: transcript, characterBudget: 10_000, overlap: 4)

        XCTAssertEqual(chunks, [transcript])
    }

    func testAlwaysMovesForwardWhenLinesAreLongerThanTheBudget() {
        let chunks = FoundationModelsAdClassifier.chunks(of: transcript, characterBudget: 10, overlap: 4)

        XCTAssertEqual(chunks.count, transcript.count)
        XCTAssertEqual(chunks.map(\.count), Array(repeating: 1, count: transcript.count))
    }
}

final class AdSkippingScanOrderTests: XCTestCase {
    func testScansUpNextFirstThenTheRestInOrder() {
        let order = AdSkippingManager.scanOrder(downloaded: ["new", "playing", "older", "next"], upNext: ["playing", "streamed", "next"])

        XCTAssertEqual(order, ["playing", "next", "new", "older"])
    }

    func testKeepsTheDownloadOrderWithoutUpNext() {
        XCTAssertEqual(AdSkippingManager.scanOrder(downloaded: ["a", "b", "c"], upNext: []), ["a", "b", "c"])
    }

    func testPutsThePlayingEpisodeBeforeUpNext() {
        XCTAssertEqual(AdSkippingManager.upNextOrder(nowPlaying: "playing", upNext: ["a", "b"]), ["playing", "a", "b"])
        XCTAssertEqual(AdSkippingManager.upNextOrder(nowPlaying: nil, upNext: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(AdSkippingManager.upNextOrder(nowPlaying: "a", upNext: ["a", "b"]), ["a", "b"], "Not listed twice")
    }

    func testListsAJustDownloadedEpisodeAfterThePlayingOneAndUpNext() {
        // Downloads come most recent first, so a new download would otherwise go above the playing episode
        let upNext = AdSkippingManager.upNextOrder(nowPlaying: "playing", upNext: ["next", "later"])

        let order = AdSkippingManager.scanOrder(downloaded: ["just-downloaded", "later", "older", "playing", "next"], upNext: upNext)

        XCTAssertEqual(order, ["playing", "next", "later", "just-downloaded", "older"])
    }
}

final class AdSkippingPlaybackTests: XCTestCase {
    private let spans = [
        AdSpan(start: 10, end: 40, kind: .hostRead, sponsor: "Acme"),
        AdSpan(start: 100, end: 130, kind: .selfPromo, sponsor: nil)
    ]

    private let allKinds = Set(AdSpan.Kind.allCases)

    func testSkipsTheAdThatContainsTheTime() {
        XCTAssertEqual(AdSkippingManager.adSkip(in: spans, at: 12, skipping: allKinds, restored: []), AdSkip(spans: [spans[0]]))
        XCTAssertNil(AdSkippingManager.adSkip(in: spans, at: 50, skipping: allKinds, restored: []))
    }

    func testOnlySkipsTheChosenKinds() {
        XCTAssertNil(AdSkippingManager.adSkip(in: spans, at: 110, skipping: [.hostRead], restored: []))
        XCTAssertEqual(AdSkippingManager.adSkip(in: spans, at: 110, skipping: [.selfPromo], restored: [])?.spans, [spans[1]])
    }

    func testDoesntSkipRestoredAdsOrTheLastSecond() {
        XCTAssertNil(AdSkippingManager.adSkip(in: spans, at: 12, skipping: allKinds, restored: [spans[0]]))
        XCTAssertNil(AdSkippingManager.adSkip(in: spans, at: 39.5, skipping: allKinds, restored: []))
    }

    func testJoinsAdsInTheSameBreak() {
        // Gaps like these, full of jingles and pauses, came from a real episode
        let adBreak = [
            AdSpan(start: 79.3, end: 107.7, kind: .inserted, sponsor: "Bank"),
            AdSpan(start: 110.3, end: 168.4, kind: .hostRead, sponsor: "Insurer"),
            AdSpan(start: 174.6, end: 200, kind: .inserted, sponsor: "Coffee"),
            AdSpan(start: 640.5, end: 668.7, kind: .inserted, sponsor: "Bank")
        ]

        let skip = AdSkippingManager.adSkip(in: adBreak, at: 80, skipping: allKinds, restored: [])

        XCTAssertEqual(skip?.spans, Array(adBreak[0...2]))
        XCTAssertEqual(skip?.end, 200)
    }

    func testStopsJoiningAtAnAdThatIsntSkipped() {
        let adBreak = [
            AdSpan(start: 10, end: 40, kind: .inserted, sponsor: nil),
            AdSpan(start: 42, end: 60, kind: .selfPromo, sponsor: nil),
            AdSpan(start: 62, end: 90, kind: .inserted, sponsor: nil)
        ]

        XCTAssertEqual(AdSkippingManager.adSkip(in: adBreak, at: 20, skipping: [.inserted], restored: [])?.end, 40)
    }

    func testUnzapsAnAdASkipBackLandsIn() {
        let ad = AdSpan(start: 100, end: 130, kind: .inserted, sponsor: nil)

        // Zapped to 130, then skipped back 15 seconds a moment later
        XCTAssertEqual(AdSkippingManager.adsToUnzap(in: [ad], from: 133, to: 118, skipping: allKinds, restored: []), [ad])
    }

    func testUnzapsAdsASkipBackJumpsOver() {
        let first = AdSpan(start: 100, end: 130, kind: .inserted, sponsor: nil)
        let second = AdSpan(start: 132, end: 160, kind: .hostRead, sponsor: nil)

        XCTAssertEqual(AdSkippingManager.adsToUnzap(in: [first, second], from: 170, to: 90, skipping: allKinds, restored: []), [first, second])
    }

    func testLeavesAdsTheSkipBackDoesntReach() {
        let earlier = AdSpan(start: 100, end: 130, kind: .inserted, sponsor: nil)
        let later = AdSpan(start: 300, end: 330, kind: .inserted, sponsor: nil)

        XCTAssertEqual(AdSkippingManager.adsToUnzap(in: [earlier, later], from: 160, to: 145, skipping: allKinds, restored: []), [], "Lands after the ad")
        XCTAssertEqual(AdSkippingManager.adsToUnzap(in: [later], from: 160, to: 145, skipping: allKinds, restored: []), [], "The ad is still ahead")
        XCTAssertEqual(AdSkippingManager.adsToUnzap(in: [earlier], from: 140, to: 150, skipping: allKinds, restored: []), [], "Not backwards")
    }

    func testOnlyUnzapsAdsThatWouldBeZapped() {
        let selfPromo = AdSpan(start: 100, end: 130, kind: .selfPromo, sponsor: nil)
        let restored = AdSpan(start: 132, end: 160, kind: .inserted, sponsor: nil)

        XCTAssertEqual(AdSkippingManager.adsToUnzap(in: [selfPromo, restored], from: 165, to: 90, skipping: [.inserted], restored: [restored]), [])
    }

    func testOnlyUnzapsAdsThatJustEnded() {
        let early = AdSpan(start: 100, end: 130, kind: .inserted, sponsor: nil)
        let recent = AdSpan(start: 200, end: 230, kind: .inserted, sponsor: nil)

        XCTAssertEqual(AdSkippingManager.adsToUnzap(in: [early, recent], from: 300, to: 90, skipping: allKinds, restored: []), [recent])
    }

    func testALongRewindLeavesAdsZapped() {
        let ad = AdSpan(start: 837, end: 887, kind: .inserted, sponsor: nil)

        // 7 minutes back, from soon after the ad to well before it
        XCTAssertEqual(AdSkippingManager.adsToUnzap(in: [ad], from: 988, to: 568, skipping: allKinds, restored: []), [])
        XCTAssertEqual(AdSkippingManager.adsToUnzap(in: [ad], from: 988, to: 720, skipping: allKinds, restored: []), [ad], "Lands within 2 minutes of the ad")
    }

    func testPlaysAPreviewedAdThroughOnceOnly() {
        let ad = AdSpan(start: 100, end: 130, kind: .inserted, sponsor: nil)

        XCTAssertEqual(AdSkippingManager.preview(ad, at: 0), ad, "Kept while the episode loads")
        XCTAssertEqual(AdSkippingManager.preview(ad, at: 97), ad)
        XCTAssertEqual(AdSkippingManager.preview(ad, at: 129.9), ad)
        XCTAssertNil(AdSkippingManager.preview(ad, at: 130), "Skipped again once it has played")
        XCTAssertNil(AdSkippingManager.preview(nil, at: 100))
    }
}

final class AdClassifierFallbackTests: XCTestCase {
    private let transcript = [TranscriptSegment(start: 0, end: 600, text: "The whole show.")]
    private let context = AdClassificationContext(podcastTitle: nil, episodeTitle: nil, duration: 600)
    private let ad = AdSpan(start: 10, end: 40, kind: .inserted, sponsor: nil)

    func testUsesTheFirstClassifierThatAnswers() async throws {
        let backup = StubClassifier(identifier: "backup") { [] }
        let result = try await AdSkippingManager.classify(transcript, context: context, using: [StubClassifier(identifier: "first") { [self.ad] }, backup])

        XCTAssertEqual(result.classifier.identifier, "first")
        XCTAssertEqual(result.spans, [ad])
        XCTAssertFalse(result.isSuspect)
        XCTAssertEqual(backup.calls.count, 0)
    }

    func testFallsBackWhenTheAnswerCantBeUsed() async throws {
        let failing = StubClassifier(identifier: "first") { throw AdSkippingError.classifierFailed("Cut off") }
        let result = try await AdSkippingManager.classify(transcript, context: context, using: [failing, StubClassifier(identifier: "backup") { [self.ad] }])

        XCTAssertEqual(result.classifier.identifier, "backup")
    }

    func testDoesntFallBackWhenTheClassifierCantBeReached() async {
        let backup = StubClassifier(identifier: "backup") { [] }
        let classifiers = [
            StubClassifier(identifier: "offline") { throw URLError(.notConnectedToInternet) },
            StubClassifier(identifier: "unauthorised") { throw AdSkippingError.classifierUnavailable("OpenRouter error: No auth credentials found") }
        ]

        for classifier in classifiers {
            do {
                _ = try await AdSkippingManager.classify(transcript, context: context, using: [classifier, backup])
                XCTFail("Expected \(classifier.identifier) to throw")
            } catch {
                XCTAssertTrue(AdSkippingError.isRetryable(error))
            }
        }
        XCTAssertEqual(backup.calls.count, 0)
    }

    func testKeepsAnImplausibleAnswerAsSuspectRatherThanFallingBack() async throws {
        let tooMany = (0..<3).map { AdSpan(start: Double($0) * 200, end: Double($0) * 200 + 150, kind: .inserted, sponsor: nil) }
        let backup = StubClassifier(identifier: "backup") { [self.ad] }
        let result = try await AdSkippingManager.classify(transcript, context: context, using: [StubClassifier(identifier: "first") { tooMany }, backup])

        XCTAssertEqual(result.classifier.identifier, "first")
        XCTAssertTrue(result.isSuspect)
        XCTAssertEqual(backup.calls.count, 0)
    }

    private final class Calls {
        var count = 0
    }

    private struct StubClassifier: AdClassifier {
        let identifier: String
        let answer: () throws -> [AdSpan]
        let calls = Calls()

        init(identifier: String, answer: @escaping () throws -> [AdSpan]) {
            self.identifier = identifier
            self.answer = answer
        }

        func adSpans(in transcript: [TranscriptSegment], context: AdClassificationContext) async throws -> [AdSpan] {
            calls.count += 1
            return try answer()
        }

        func boundaryWordIndices(for requests: [AdBoundaryRequest]) async throws -> [Int?] {
            requests.map { _ in nil }
        }
    }
}

final class AdPlausibilityTests: XCTestCase {
    /// Someone talking throughout, one word every half a second
    private let talking = stride(from: 0.0, to: 300, by: 0.5).map { TimedWord(start: $0, end: $0 + 0.4, text: "word") }

    func testDropsAdsTooShortForTheirKind() {
        // In the middle of the show, with talking before and after
        let spans = [
            AdSpan(start: 100, end: 106, kind: .hostRead, sponsor: nil),
            AdSpan(start: 110, end: 124.3, kind: .inserted, sponsor: nil),
            AdSpan(start: 130, end: 137, kind: .crossPromo, sponsor: nil),
            AdSpan(start: 140, end: 145.2, kind: .selfPromo, sponsor: nil),
            AdSpan(start: 150, end: 154, kind: .selfPromo, sponsor: nil)
        ]

        let cleaned = OpenRouterAdClassifier(apiKey: "", model: "").cleanedUp(spans, duration: 300, words: talking)

        XCTAssertEqual(cleaned.map(\.start), [110, 140])
    }

    func testShortFalsePositivesCantJoinIntoABreak() {
        // Two real ads 10s apart, with a 6s "host read" between them that would otherwise bridge the gap
        let spans = [
            AdSpan(start: 100, end: 130, kind: .inserted, sponsor: nil),
            AdSpan(start: 133, end: 139, kind: .hostRead, sponsor: nil),
            AdSpan(start: 140, end: 170, kind: .inserted, sponsor: nil)
        ]

        let cleaned = OpenRouterAdClassifier(apiKey: "", model: "").cleanedUp(spans, duration: 300, words: talking)
        let skip = AdSkippingManager.adSkip(in: cleaned, at: 105, skipping: Set(AdSpan.Kind.allCases), restored: [])

        XCTAssertEqual(skip?.end, 130)
    }

    func testKeepsAShortPreRoll() {
        // An 11.7s ad, then another short one, then "This is The Guardian.", then the show
        let telstra = AdSpan(start: 0.4, end: 12.1, kind: .inserted, sponsor: "Telstra")
        let medibank = AdSpan(start: 15, end: 25, kind: .inserted, sponsor: "Medibank")
        let ident = AdSpan(start: 33.9, end: 35.3, kind: .networkBranding, sponsor: "The Guardian")
        let words = stride(from: 0.5, to: 12, by: 0.5).map { TimedWord(start: $0, end: $0 + 0.4, text: "ad") }
            + stride(from: 15.5, to: 25, by: 0.5).map { TimedWord(start: $0, end: $0 + 0.4, text: "ad") }
            + [TimedWord(start: 33.9, end: 35.3, text: "Guardian.")]
            + stride(from: 41.0, to: 300, by: 0.5).map { TimedWord(start: $0, end: $0 + 0.4, text: "show") }

        let cleaned = OpenRouterAdClassifier(apiKey: "", model: "").cleanedUp([telstra, medibank, ident], duration: 300, words: words)

        XCTAssertEqual(cleaned, [telstra, medibank, ident])
    }

    func testKeepsAShortPostRoll() {
        let ad = AdSpan(start: 290, end: 299, kind: .inserted, sponsor: nil)
        let words = stride(from: 0.0, to: 289, by: 0.5).map { TimedWord(start: $0, end: $0 + 0.4, text: "show") }

        XCTAssertEqual(OpenRouterAdClassifier(apiKey: "", model: "").cleanedUp([ad], duration: 300, words: words), [ad])
    }

    func testLeavesShortAdsForLaterBeforeTheirEdgesArePlaced() {
        // Their lines can be shorter than the ad and its music
        let short = AdSpan(start: 100.4, end: 112.1, kind: .inserted, sponsor: nil)
        XCTAssertEqual(OpenRouterAdClassifier(apiKey: "", model: "").cleanedUp([short], duration: 300), [short])
    }

    func testFlagsImplausibleResults() {
        func ads(_ count: Int, each length: TimeInterval) -> [AdSpan] {
            (0..<count).map { AdSpan(start: Double($0) * 100, end: Double($0) * 100 + length, kind: .inserted, sponsor: nil) }
        }

        // A real 26 minute news episode: 8 ads, 23% of it
        XCTAssertFalse(EpisodeAdAnalysis.looksWrong(ads(8, each: 44.5), duration: 1560))
        // Half the episode
        XCTAssertTrue(EpisodeAdAnalysis.looksWrong(ads(3, each: 300), duration: 1800))
        // 54 ads in 45 minutes
        XCTAssertTrue(EpisodeAdAnalysis.looksWrong(ads(54, each: 6), duration: 2700))
        // A few ads in a short episode isn't too many an hour
        XCTAssertFalse(EpisodeAdAnalysis.looksWrong(ads(3, each: 15), duration: 600))
    }

    /// Three breaks of three or four back-to-back ads in 20 minutes: 10 ads, 30 an hour, but only 3 breaks
    private let backToBackBreaks: [AdSpan] = [(0.0, 3), (500, 4), (1000, 3)].flatMap { start, count in
        (0..<count).map { index -> AdSpan in
            let adStart = start + Double(index) * 33
            return AdSpan(start: adStart, end: adStart + 30, kind: .inserted, sponsor: nil)
        }
    }

    func testCountsBackToBackAdsAsOneBreak() {
        XCTAssertEqual(EpisodeAdAnalysis.breakCount(backToBackBreaks), 3)
        XCTAssertFalse(EpisodeAdAnalysis.looksWrong(backToBackBreaks, duration: 1200))
    }

    func testRejudgesStoredSuspectAnalyses() throws {
        var analysis = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "e", analyzedAt: Date(), classifier: "openrouter", audioFileSize: 1, transcriptSegmentCount: 1, spans: backToBackBreaks)
        analysis.isSuspect = true
        analysis.timings = AdScanTimings(audioDuration: 1200)

        XCTAssertFalse(analysis.rejudged(duration: 1200).isSuspect)
        // Falls back to the transcribed audio's length when the episode's isn't known
        XCTAssertFalse(analysis.rejudged(duration: 0).isSuspect)
        // Still too many breaks an hour in a much shorter episode
        let spread = (0..<8).map { AdSpan(start: Double($0) * 100, end: Double($0) * 100 + 20, kind: .inserted, sponsor: nil) }
        var tooMany = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "e", analyzedAt: Date(), classifier: "openrouter", audioFileSize: 1, transcriptSegmentCount: 1, spans: spread)
        tooMany.isSuspect = true
        XCTAssertTrue(tooMany.rejudged(duration: 900).isSuspect)
    }

    func testRemembersSuspectAnalyses() throws {
        var analysis = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "e", analyzedAt: Date(), classifier: "on-device", audioFileSize: 1, transcriptSegmentCount: 1, spans: [])
        XCTAssertFalse(analysis.isSuspect)
        analysis.isSuspect = true
        let decoded = try JSONDecoder().decode(EpisodeAdAnalysis.self, from: JSONEncoder().encode(analysis))
        XCTAssertTrue(decoded.isSuspect)
    }
}

final class TranscriptLineTests: XCTestCase {
    func testBreaksLinesAtSentencesPausesAndTheMaximumLength() {
        let words = [
            TimedWord(start: 0, end: 0.5, text: "Hello"),
            TimedWord(start: 0.5, end: 1, text: "there."),
            TimedWord(start: 1.1, end: 1.5, text: "We'll"),
            TimedWord(start: 1.5, end: 2, text: "be"),
            // A pause before the next word
            TimedWord(start: 3, end: 3.5, text: "right"),
            TimedWord(start: 3.5, end: 6, text: "back"),
            TimedWord(start: 6, end: 9, text: "after"),
            TimedWord(start: 9, end: 9.5, text: "this")
        ]

        let lines = TranscriptSegment.lines(from: words, maxDuration: 5, pause: 0.5)

        XCTAssertEqual(lines.map(\.text), ["Hello there.", "We'll be", "right back", "after this"])
        XCTAssertEqual(lines.map(\.start), [0, 1.1, 3, 6])
        XCTAssertEqual(lines.map(\.end), [1, 2, 6, 9.5])
        XCTAssertEqual(lines[1].words, Array(words[2...3]))
    }
}

final class AdBoundaryRefinerTests: XCTestCase {
    private let words = (0..<60).map { index in
        TimedWord(start: Double(index), end: Double(index) + 0.8, text: "word\(index)")
    }

    private let context = AdClassificationContext(podcastTitle: nil, episodeTitle: nil, duration: 60)

    func testShowsTheWordsAroundEachEdge() {
        let window = AdBoundaryRefiner.window(around: 30, in: words)

        XCTAssertEqual(window.first?.start, 15)
        XCTAssertEqual(window.last?.start, 45)
    }

    func testMovesEdgesOntoTheChosenWords() async throws {
        // Picks the word 3 before each edge's window midpoint for the start, and the one 2 after for the end
        let classifier = FakeClassifier { request in
            let middle = request.words.firstIndex { $0.start >= (request.edge == .start ? request.ad.start : request.ad.end) } ?? 0
            return request.edge == .start ? middle - 3 : middle + 2
        }

        let spans = [AdSpan(start: 20, end: 40, kind: .inserted, sponsor: nil), AdSpan(start: 45, end: 55, kind: .hostRead, sponsor: nil)]

        let refined = try await AdBoundaryRefiner(classifier: classifier).refine(spans, words: words, context: context)

        XCTAssertEqual(refined, [AdSpan(start: 17, end: 42.8, kind: .inserted, sponsor: nil), AdSpan(start: 42, end: 57.8, kind: .hostRead, sponsor: nil)])
        // Every edge goes in one request
        XCTAssertEqual(classifier.requestCounter.count, 1)
    }

    func testKeepsEdgesTheClassifierCantPlace() async throws {
        let span = AdSpan(start: 20, end: 40, kind: .inserted, sponsor: nil)

        let notFound = try await AdBoundaryRefiner(classifier: FakeClassifier { _ in nil }).refine([span], words: words, context: context)
        let outOfRange = try await AdBoundaryRefiner(classifier: FakeClassifier { _ in 500 }).refine([span], words: words, context: context)
        let failing = try await AdBoundaryRefiner(classifier: FakeClassifier { _ in throw AdSkippingError.classifierFailed("Cut off") }).refine([span], words: words, context: context)

        XCTAssertEqual(notFound, [span])
        XCTAssertEqual(outOfRange, [span])
        XCTAssertEqual(failing, [span])
    }

    func testThrowsWhenTheClassifierCantBeReached() async {
        let span = AdSpan(start: 20, end: 40, kind: .inserted, sponsor: nil)

        do {
            _ = try await AdBoundaryRefiner(classifier: FakeClassifier { _ in throw URLError(.notConnectedToInternet) }).refine([span], words: words, context: context)
            XCTFail("Expected refining to throw")
        } catch {
            XCTAssertTrue(AdSkippingError.isRetryable(error))
        }
    }

    private final class Counter {
        var count = 0
    }

    private struct FakeClassifier: AdClassifier {
        let boundary: (AdBoundaryRequest) throws -> Int?
        var requestCounter = Counter()

        var identifier: String {
            "fake"
        }

        func adSpans(in transcript: [TranscriptSegment], context: AdClassificationContext) async throws -> [AdSpan] {
            []
        }

        func boundaryWordIndices(for requests: [AdBoundaryRequest]) async throws -> [Int?] {
            requestCounter.count += 1
            return try requests.map(boundary)
        }
    }
}

final class AudioBoundarySnapperTests: XCTestCase {
    /// Levels in 20ms blocks, starting at 0s
    private func levels(_ stretches: [(seconds: Double, level: Float)]) -> [Float] {
        stretches.flatMap { Array(repeating: $0.level, count: Int(($0.seconds / 0.02).rounded())) }
    }

    func testMovesAnEndEdgeOntoTheSilenceAfterIt() {
        // Ad speech, a jingle, then silence from 2.5s to 3s
        let levels = levels([(2, -20), (0.5, -15), (0.5, -70), (1, -20)])

        let snapped = AudioBoundarySnapper.snappedTime(near: 2, allowed: 2...4, levels: levels, levelsStart: 0)

        XCTAssertEqual(snapped ?? 0, 2.75, accuracy: 0.01)
    }

    func testNeverMovesAnEdgeInwards() {
        // Silence only before an end edge, which would cut the ad short
        let levels = levels([(1, -20), (0.5, -70), (2.5, -20)])

        XCTAssertNil(AudioBoundarySnapper.snappedTime(near: 2, allowed: 2...4, levels: levels, levelsStart: 0))
    }

    func testFallsBackToASuddenChangeInLoudness() {
        // A jingle starts at 1.5s, with no silence anywhere
        let levels = levels([(1.5, -38), (2.5, -14)])

        let snapped = AudioBoundarySnapper.snappedTime(near: 2, allowed: 0...2, levels: levels, levelsStart: 0)

        XCTAssertEqual(snapped ?? 0, 1.5, accuracy: 0.01)
    }

    func testLeavesEdgesWithNothingNearby() {
        XCTAssertNil(AudioBoundarySnapper.snappedTime(near: 2, allowed: 0...4, levels: levels([(4, -20)]), levelsStart: 0))
    }

    func testStaysBetweenTheNeighbouringWords() {
        let span = AdSpan(start: 10, end: 20, kind: .inserted, sponsor: nil)
        let words = [
            TimedWord(start: 8, end: 9, text: "show"),
            TimedWord(start: 10, end: 11, text: "ad"),
            TimedWord(start: 19, end: 20, text: "ad"),
            TimedWord(start: 21, end: 22, text: "show")
        ]

        XCTAssertEqual(AudioBoundarySnapper.startRange(for: span, words: words), 9...10)
        XCTAssertEqual(AudioBoundarySnapper.endRange(for: span, words: words), 20...21)
    }
}

final class AdSkippingPodcastSettingTests: XCTestCase {
    private var directory: URL!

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

    @MainActor
    func testFindsAdsInEveryPodcastUntilOneIsTurnedOff() {
        let manager = AdSkippingManager(store: AdSpanStore(directory: directory))
        XCTAssertTrue(manager.isFindingAds(podcastUuid: "podcast"))

        manager.setFindingAds(false, podcastUuid: "podcast")
        XCTAssertFalse(manager.isFindingAds(podcastUuid: "podcast"))
        XCTAssertTrue(manager.isTranscribing(podcastUuid: "podcast"), "Turning off Find Ads leaves it transcribed")
        XCTAssertTrue(manager.isFindingAds(podcastUuid: "other"))

        let episode = Episode()
        episode.podcastUuid = "podcast"
        XCTAssertFalse(manager.isFindingAds(episode))
        XCTAssertTrue(manager.isTranscribing(episode))
        XCTAssertTrue(manager.isFindingAds(UserEpisode()))

        // Remembered across launches
        let relaunched = AdSkippingManager(store: AdSpanStore(directory: directory))
        XCTAssertFalse(relaunched.isFindingAds(podcastUuid: "podcast"))
        XCTAssertTrue(relaunched.isTranscribing(podcastUuid: "podcast"))

        manager.setFindingAds(true, podcastUuid: "podcast")
        XCTAssertTrue(manager.isFindingAds(podcastUuid: "podcast"))
    }

    @MainActor
    func testFindingAdsIsOffWhileTranscribingIs() {
        let manager = AdSkippingManager(store: AdSpanStore(directory: directory))
        let episode = Episode()
        episode.podcastUuid = "podcast"

        manager.setTranscribing(false, podcastUuid: "podcast")
        XCTAssertFalse(manager.isTranscribing(podcastUuid: "podcast"))
        XCTAssertFalse(manager.isFindingAds(podcastUuid: "podcast"), "Ads are found in the transcript, so there's nothing to find them in")
        XCTAssertFalse(manager.isTranscribing(episode))
        XCTAssertFalse(manager.isFindingAds(episode))
        XCTAssertTrue(manager.isTranscribing(podcastUuid: "other"))
        XCTAssertFalse(AdSkippingManager(store: AdSpanStore(directory: directory)).isTranscribing(podcastUuid: "podcast"), "Remembered across launches")

        // Find Ads comes back as it was
        manager.setTranscribing(true, podcastUuid: "podcast")
        XCTAssertTrue(manager.isFindingAds(podcastUuid: "podcast"))
        manager.setFindingAds(false, podcastUuid: "podcast")
        manager.setTranscribing(false, podcastUuid: "podcast")
        manager.setTranscribing(true, podcastUuid: "podcast")
        XCTAssertFalse(manager.isFindingAds(podcastUuid: "podcast"))
    }

    func testScanForAdsOffBecomesBothOff() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AdSkippingPodcastSettingTests"))
        defaults.removePersistentDomain(forName: "AdSkippingPodcastSettingTests")
        defer { defaults.removePersistentDomain(forName: "AdSkippingPodcastSettingTests") }
        defaults.set(["ad-free"], forKey: "AdSkippingUnscannedPodcasts")

        XCTAssertEqual(AdSkippingManager.loadUntranscribedPodcasts(from: defaults), ["ad-free"])
        XCTAssertEqual(defaults.stringArray(forKey: "AdSkippingUntranscribedPodcasts"), ["ad-free"], "Saved, so turning Find Ads off later doesn't turn transcribing off too")

        // Once saved, Find Ads is separate
        defaults.set(["ad-free", "transcribed"], forKey: "AdSkippingUnscannedPodcasts")
        XCTAssertEqual(AdSkippingManager.loadUntranscribedPodcasts(from: defaults), ["ad-free"])
    }

    func testScanForAdsOnBecomesBothOn() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AdSkippingPodcastSettingTests"))
        defaults.removePersistentDomain(forName: "AdSkippingPodcastSettingTests")
        defer { defaults.removePersistentDomain(forName: "AdSkippingPodcastSettingTests") }

        XCTAssertEqual(AdSkippingManager.loadUntranscribedPodcasts(from: defaults), [])
        XCTAssertEqual(defaults.stringArray(forKey: "AdSkippingUntranscribedPodcasts"), [])
    }
}

final class AdZappingSwitchTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: "AdSkippingEnabled")
        UserDefaults.standard.removeObject(forKey: "AdSkippingUnscannedPodcasts")
        UserDefaults.standard.removeObject(forKey: "AdSkippingUntranscribedPodcasts")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "AdSkippingEnabled")
        UserDefaults.standard.removeObject(forKey: "AdSkippingUnscannedPodcasts")
        UserDefaults.standard.removeObject(forKey: "AdSkippingUntranscribedPodcasts")
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    @MainActor
    func testTurningItOffStopsScanningEverythingAndKeepsWhatWasFound() throws {
        let store = AdSpanStore(directory: directory)
        let analysis = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "episode", analyzedAt: Date(), classifier: "openrouter", audioFileSize: 100, transcriptSegmentCount: 1, spans: [])
        try store.save(analysis)
        let manager = AdSkippingManager(store: store)
        let episode = Episode()
        episode.podcastUuid = "podcast"
        XCTAssertTrue(manager.isEnabled)
        XCTAssertTrue(manager.isFindingAds(episode))

        manager.setEnabled(false)
        XCTAssertFalse(manager.isFindingAds(episode))
        XCTAssertFalse(manager.isTranscribing(episode))
        XCTAssertFalse(manager.isFindingAds(UserEpisode()))
        XCTAssertFalse(manager.isTranscribing(UserEpisode()))
        XCTAssertNil(manager.scanProgress(for: episode), "Up Next shows the usual green tick")
        XCTAssertEqual(AdZappingDetails.status(for: episode, analysis: nil, manager: manager), L10n.adSkippingStatusOff)
        // Each podcast's own setting is left as it was
        XCTAssertTrue(manager.isFindingAds(podcastUuid: "podcast"))
        // Remembered across launches
        XCTAssertFalse(AdSkippingManager(store: AdSpanStore(directory: directory)).isEnabled)

        manager.setEnabled(true)
        XCTAssertTrue(manager.isFindingAds(episode))
        XCTAssertNotNil(store.analysis(for: "episode"))
    }
}

final class TranscriptStoreTests: XCTestCase {
    private var directory: URL!

    private let transcript = [
        TranscriptSegment(start: 0, end: 1, text: "Hello there.", words: [TimedWord(start: 0, end: 0.5, text: "Hello"), TimedWord(start: 0.5, end: 1, text: "there.")])
    ]

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testReusesTheTranscriptForTheSameFile() throws {
        try TranscriptStore(directory: directory).save(transcript, for: "episode", audioFileSize: 100, audioDuration: 1)

        let saved = TranscriptStore(directory: directory).transcript(for: "episode", audioFileSize: 100)

        XCTAssertEqual(saved?.segments, transcript)
        XCTAssertEqual(saved?.audioDuration, 1)
    }

    func testIgnoresTheTranscriptOfADifferentDownload() throws {
        let store = TranscriptStore(directory: directory)
        try store.save(transcript, for: "episode", audioFileSize: 100, audioDuration: 1)

        XCTAssertNil(store.transcript(for: "episode", audioFileSize: 200))
    }

    func testDeletesTranscriptsOfEpisodesThatArentDownloaded() throws {
        let store = TranscriptStore(directory: directory)
        try store.save(transcript, for: "kept", audioFileSize: 100, audioDuration: 1)
        try store.save(transcript, for: "deleted", audioFileSize: 100, audioDuration: 1)

        store.removeAll(except: ["kept"])

        XCTAssertNotNil(store.transcript(for: "kept", audioFileSize: 100))
        XCTAssertNil(store.transcript(for: "deleted", audioFileSize: 100))
    }

    func testKnowsWhichFileWasTranscribedWithoutReadingIt() throws {
        let store = TranscriptStore(directory: directory)
        try store.save(transcript, for: "episode", audioFileSize: 100, audioDuration: 1)

        XCTAssertTrue(store.hasTranscript(for: "episode", audioFileSize: 100))
        XCTAssertFalse(store.hasTranscript(for: "episode", audioFileSize: 200))
        XCTAssertFalse(store.hasTranscript(for: "other", audioFileSize: 100))
    }

    func testOnlyKeepsTheTranscriptOfTheLatestDownload() throws {
        let store = TranscriptStore(directory: directory)
        try store.save(transcript, for: "episode", audioFileSize: 100, audioDuration: 1)
        try store.save(transcript, for: "episode", audioFileSize: 200, audioDuration: 1)

        XCTAssertFalse(store.hasTranscript(for: "episode", audioFileSize: 100))
        XCTAssertNotNil(store.transcript(for: "episode", audioFileSize: 200))
    }

    func testMovesTranscriptsSavedWithoutTheFileSizeInTheirName() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy: [String: Any] = ["formatVersion": TranscriptStore.formatVersion, "audioFileSize": 100, "audioDuration": 1, "segments": [["start": 0, "end": 1, "text": "Hello there.", "words": []]]]
        try JSONSerialization.data(withJSONObject: legacy).write(to: directory.appendingPathComponent("episode.json"))
        try Data("not a transcript".utf8).write(to: directory.appendingPathComponent("broken.json"))

        let store = TranscriptStore(directory: directory)
        store.migrateLegacyFiles()

        XCTAssertTrue(store.hasTranscript(for: "episode", audioFileSize: 100))
        XCTAssertFalse(store.hasTranscript(for: "episode", audioFileSize: 200))
        XCTAssertEqual(store.transcript(for: "episode", audioFileSize: 100)?.segments.first?.text, "Hello there.")
        XCTAssertFalse(store.hasTranscript(for: "broken", audioFileSize: nil))
    }
}

final class CancellableAnalysisTests: XCTestCase {
    func testStopsTheAnalysisWhenTheTaskIsCancelled() async {
        let analysis = FakeAnalysis()
        let done = expectation(description: "Analysis returned")
        let task = Task {
            defer { done.fulfill() }
            try await CancellableAnalysis.run({ await analysis.runUntilStopped() }, cancel: { analysis.stop() })
        }

        task.cancel()
        await fulfillment(of: [done], timeout: 5)

        XCTAssertTrue(analysis.wasStopped)
        do {
            try await task.value
            XCTFail("A cancelled analysis has incomplete results, so it should throw")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testReportsAnErrorFromStoppingTheAnalysisAsACancellation() async {
        let analysis = FakeAnalysis()
        let done = expectation(description: "Analysis returned")
        let task = Task {
            defer { done.fulfill() }
            try await CancellableAnalysis.run({
                await analysis.runUntilStopped()
                throw URLError(.cancelled)
            }, cancel: { analysis.stop() })
        }

        task.cancel()
        await fulfillment(of: [done], timeout: 5)

        do {
            try await task.value
            XCTFail("A cancelled analysis should throw")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testReturnsAnAnalysisThatFinishesWithoutBeingCancelled() async throws {
        let analysis = FakeAnalysis()

        try await CancellableAnalysis.run({}, cancel: { analysis.stop() })

        XCTAssertFalse(analysis.wasStopped)
    }

    /// Like `SpeechAnalyzer`, carries on regardless of its task being cancelled, until it's told to stop
    private final class FakeAnalysis: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var waiter: CheckedContinuation<Void, Never>?

        var wasStopped: Bool {
            lock.withLock { stopped }
        }

        func runUntilStopped() async {
            await withCheckedContinuation { continuation in
                let alreadyStopped = lock.withLock {
                    if !stopped { waiter = continuation }
                    return stopped
                }
                if alreadyStopped {
                    continuation.resume()
                }
            }
        }

        func stop() {
            let waiter = lock.withLock {
                stopped = true
                defer { self.waiter = nil }
                return self.waiter
            }
            waiter?.resume()
        }
    }
}

final class AdScanTimingsTests: XCTestCase {
    func testShowsStepsUnderAMinuteInSeconds() {
        XCTAssertTrue(AdZappingDetails.formatTimeTaken(0.04).contains("0"))
        XCTAssertFalse(AdZappingDetails.formatTimeTaken(0.4).contains(":"), "Not rounded to 0:00")
        XCTAssertTrue(AdZappingDetails.formatTimeTaken(0.4).contains("0.4"))
        XCTAssertTrue(AdZappingDetails.formatTimeTaken(12.3).contains("12"))
        XCTAssertTrue(AdZappingDetails.formatTimeTaken(65).contains(":"))
    }

    func testReadsTimingsSavedBeforeEdgesWereCounted() throws {
        let json = #"{"audioDuration":1800,"transcription":60,"firstPass":20,"edgePass":8,"audioSnapping":0.2}"#

        let timings = try JSONDecoder().decode(AdScanTimings.self, from: Data(json.utf8))

        XCTAssertEqual(timings.audioSnapping, 0.2)
        XCTAssertNil(timings.snappedEdges)
        XCTAssertNil(timings.edgeCount)
        XCTAssertNil(timings.audioUnreadable)
    }

    func testSaysWhenTheAudioCouldntBeRead() async {
        let ad = AdSpan(start: 10, end: 40, kind: .inserted, sponsor: nil)

        let result = await AudioBoundarySnapper.snap([ad], words: [], fileURL: URL(fileURLWithPath: "/nonexistent/episode.mp3"))

        XCTAssertFalse(result.couldReadFile)
        XCTAssertEqual(result.movedEdges, 0)
        XCTAssertEqual(result.spans, [ad])
    }
}

final class AdScanStageTests: XCTestCase {
    func testSendsADownloadWithATranscriptStraightToFindingAds() {
        XCTAssertEqual(AdSkippingManager.nextStep(plan: .full, hasTranscript: true), .findAds)
    }

    func testTranscribesFirstWhenThereIsNoTranscript() {
        XCTAssertEqual(AdSkippingManager.nextStep(plan: .full, hasTranscript: false), .transcribe)
        XCTAssertEqual(AdSkippingManager.nextStep(plan: .transcribeOnly, hasTranscript: false), .transcribe)
    }

    func testATranscriptMadeAheadOfTimeWaitsForUpNext() {
        XCTAssertEqual(AdSkippingManager.nextStep(plan: .transcribeOnly, hasTranscript: true), .wait(.waitingForUpNext))
        XCTAssertEqual(AdSkippingManager.nextStep(plan: .waitingForUpNext, hasTranscript: true), .wait(.waitingForUpNext))
    }

    func testWaitsForPowerToTranscribe() {
        XCTAssertEqual(AdSkippingManager.nextStep(plan: .waitingForPower, hasTranscript: false), .wait(.waitingForPower))
    }

    func testHandsOverOnceTranscribedIfItsAdsAreDue() {
        let conditions = AdSkippingManager.ScanConditions(isCharging: true, isLowPowerMode: false, isHot: false)

        // In the window: transcribed, then straight on to finding ads
        let inWindow = AdSkippingManager.scanPlan(requested: false, inDetectionWindow: true, hasTranscript: true, conditions: conditions)
        XCTAssertEqual(AdSkippingManager.nextStep(plan: inWindow, hasTranscript: true), .findAds)

        // Further down Up Next: transcribed ahead of time, and waits
        let outside = AdSkippingManager.scanPlan(requested: false, inDetectionWindow: false, hasTranscript: true, conditions: conditions)
        XCTAssertEqual(AdSkippingManager.nextStep(plan: outside, hasTranscript: true), .wait(.waitingForUpNext))
    }

    func testOnlyTranscribesWhenAdsArentFound() {
        // Transcribed under the same limits, wherever it is in Up Next, and never sent on to find its ads
        for plan in [AdSkippingManager.ScanPlan.full, .transcribeOnly] {
            XCTAssertEqual(AdSkippingManager.nextStep(plan: plan, hasTranscript: false, findsAds: false), .transcribe)
            XCTAssertEqual(AdSkippingManager.nextStep(plan: plan, hasTranscript: true, findsAds: false), .done)
        }
        XCTAssertEqual(AdSkippingManager.nextStep(plan: .waitingForUpNext, hasTranscript: true, findsAds: false), .done, "Doesn't wait to find ads it won't find")
        XCTAssertEqual(AdSkippingManager.nextStep(plan: .waitingForPower, hasTranscript: false, findsAds: false), .wait(.waitingForPower))
    }

    @MainActor
    func testOnDeviceWorkTakesTurns() async {
        let gate = OnDeviceWorkGate()
        var events: [String] = []

        await gate.acquire()
        events.append("transcribing")

        let onDevice = Task { @MainActor in
            await gate.acquire()
            events.append("on-device model")
            gate.release()
        }
        // Give the on-device model the chance to start, which it can't while transcribing
        await Task.yield()
        await Task.yield()
        events.append("transcribed")
        gate.release()

        await onDevice.value
        XCTAssertEqual(events, ["transcribing", "transcribed", "on-device model"])

        // And it's free again afterwards
        await gate.acquire()
        gate.release()
    }

    func testFindsAdsInUpToThreeEpisodesAtOnce() {
        XCTAssertEqual(AdSkippingManager.Stage.detection.slots, 3)

        let queue = ["a", "b", "c", "d", "e"]
        XCTAssertEqual(AdSkippingManager.episodesToStart(queue: queue, running: [], slots: 3, imminent: []), ["a", "b", "c"])
        // Only the slots that are free
        XCTAssertEqual(AdSkippingManager.episodesToStart(queue: queue, running: ["x", "y"], slots: 1, imminent: []), ["a"])
        XCTAssertEqual(AdSkippingManager.episodesToStart(queue: queue, running: ["x", "y", "z"], slots: 0, imminent: []), [])
    }

    func testTranscribesOneAtATime() {
        XCTAssertEqual(AdSkippingManager.Stage.transcription.slots, 1)
    }

    func testFindsAdsInThePlayingAndNextUpEpisodesFirst() {
        let queue = ["a", "b", "c", "d", "e"]
        XCTAssertEqual(AdSkippingManager.episodesToStart(queue: queue, running: [], slots: 3, imminent: ["e", "d"]), ["d", "e", "a"])
        XCTAssertEqual(AdSkippingManager.episodesToStart(queue: queue, running: [], slots: 1, imminent: ["e"]), ["e"])
    }

    func testDoesntStartAnEpisodeThatsAlreadyBeingWorkedOn() {
        XCTAssertEqual(AdSkippingManager.episodesToStart(queue: ["a", "b", "c"], running: ["a"], slots: 2, imminent: ["a"]), ["b", "c"])
    }

    func testOnlyStartsThePlayingAndNextUpEpisodesWhilePlayingInTheBackground() {
        let queue = ["a", "b", "c", "d"]
        XCTAssertEqual(AdSkippingManager.episodesToStart(queue: queue, running: [], slots: 3, imminent: ["d", "b"], onlyImminent: true), ["b", "d"])
        XCTAssertEqual(AdSkippingManager.episodesToStart(queue: queue, running: ["b"], slots: 3, imminent: ["d", "b"], onlyImminent: true), ["d"])
        // Nothing else starts, even with slots free
        XCTAssertEqual(AdSkippingManager.episodesToStart(queue: queue, running: [], slots: 1, imminent: [], onlyImminent: true), [])
    }

    func testPausesWhenBackgroundTimeRunsOutWithNothingPlaying() {
        XCTAssertEqual(AdSkippingManager.whenBackgroundTimeRunsOut(isPlaying: false), .pause)
    }

    func testCarriesOnWhenBackgroundTimeRunsOutWhilePlaying() {
        XCTAssertEqual(AdSkippingManager.whenBackgroundTimeRunsOut(isPlaying: true), .carryOnWithImminent)
    }

    @MainActor
    func testTheOnDeviceModelFindsAdsInOneEpisodeAtATime() async throws {
        let tracker = ConcurrencyTracker()
        let classifier = TakingTurnsClassifier(base: SlowOnDeviceClassifier(tracker: tracker), gate: OnDeviceWorkGate())
        let context = AdClassificationContext(podcastTitle: nil, episodeTitle: nil, duration: 600)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    _ = try await classifier.adSpans(in: [], context: context)
                }
            }
            try await group.waitForAll()
        }

        let counts = await tracker.counts
        XCTAssertEqual(counts.calls, 3)
        XCTAssertEqual(counts.mostAtOnce, 1)
    }

    private actor ConcurrencyTracker {
        private var running = 0
        private var calls = 0
        private var mostAtOnce = 0

        var counts: (calls: Int, mostAtOnce: Int) {
            (calls, mostAtOnce)
        }

        func started() {
            calls += 1
            running += 1
            mostAtOnce = max(mostAtOnce, running)
        }

        func finished() {
            running -= 1
        }
    }

    private struct SlowOnDeviceClassifier: AdClassifier {
        let tracker: ConcurrencyTracker

        var identifier: String {
            "on-device"
        }

        var runsOnDevice: Bool {
            true
        }

        func adSpans(in transcript: [TranscriptSegment], context: AdClassificationContext) async throws -> [AdSpan] {
            await tracker.started()
            try await Task.sleep(for: .milliseconds(20))
            await tracker.finished()
            return []
        }

        func boundaryWordIndices(for requests: [AdBoundaryRequest]) async throws -> [Int?] {
            requests.map { _ in nil }
        }
    }
}

final class AdScanLimitTests: XCTestCase {
    private let charging = AdSkippingManager.ScanConditions(isCharging: true, isLowPowerMode: false, isHot: false)
    private let onBattery = AdSkippingManager.ScanConditions(isCharging: false, isLowPowerMode: false, isHot: false)
    private let lowPower = AdSkippingManager.ScanConditions(isCharging: false, isLowPowerMode: true, isHot: false)
    private let hot = AdSkippingManager.ScanConditions(isCharging: true, isLowPowerMode: false, isHot: true)

    func testWindowIsThePlayingEpisodeAndTheTopOfUpNext() {
        XCTAssertEqual(AdSkippingManager.detectionWindow(nowPlaying: "playing", upNext: ["a", "b", "c", "d"], limit: 3), ["playing", "a", "b", "c"])
        XCTAssertEqual(AdSkippingManager.detectionWindow(nowPlaying: nil, upNext: ["a", "b"], limit: 3), ["a", "b"])
        XCTAssertNil(AdSkippingManager.detectionWindow(nowPlaying: "playing", upNext: ["a"], limit: nil), "All downloads")
    }

    func testFindsAdsInTheWindowOnBattery() {
        XCTAssertEqual(plan(inWindow: true, hasTranscript: false, conditions: onBattery), .full)
        XCTAssertEqual(plan(inWindow: true, hasTranscript: true, conditions: onBattery), .full)
    }

    func testOnlyTranscribesOutsideTheWindowWhileCharging() {
        XCTAssertEqual(plan(inWindow: false, hasTranscript: false, conditions: charging), .transcribeOnly)
        XCTAssertEqual(plan(inWindow: false, hasTranscript: false, conditions: onBattery), .waitingForPower)
        XCTAssertEqual(plan(inWindow: false, hasTranscript: true, conditions: charging), .waitingForUpNext)
        XCTAssertEqual(plan(inWindow: false, hasTranscript: true, conditions: onBattery), .waitingForUpNext)
    }

    func testDoesntTranscribeInLowPowerModeOrWhenHot() {
        XCTAssertEqual(plan(inWindow: true, hasTranscript: false, conditions: lowPower), .waitingForPower)
        XCTAssertEqual(plan(inWindow: true, hasTranscript: false, conditions: hot), .waitingForPower)
        XCTAssertEqual(plan(inWindow: false, hasTranscript: false, conditions: hot), .waitingForPower)
        XCTAssertEqual(plan(inWindow: true, hasTranscript: true, conditions: lowPower), .full, "Finding ads in a saved transcript needs no transcribing")
    }

    func testScanningEverythingWithoutAWindow() {
        let inWindow = AdSkippingManager.detectionWindow(nowPlaying: nil, upNext: [], limit: nil)?.contains("anything") ?? true
        XCTAssertEqual(plan(inWindow: inWindow, hasTranscript: false, conditions: onBattery), .full)
    }

    func testAScanTheListenerAskedForIgnoresTheLimits() {
        for conditions in [charging, onBattery, lowPower, hot] {
            XCTAssertEqual(AdSkippingManager.scanPlan(requested: true, inDetectionWindow: false, hasTranscript: false, conditions: conditions), .full)
        }
    }

    private func plan(inWindow: Bool, hasTranscript: Bool, conditions: AdSkippingManager.ScanConditions) -> AdSkippingManager.ScanPlan {
        AdSkippingManager.scanPlan(requested: false, inDetectionWindow: inWindow, hasTranscript: hasTranscript, conditions: conditions)
    }
}

final class AdScanFailureTests: XCTestCase {
    private var directory: URL!

    private let failure = AdScanFailure(audioFileSize: 100, classifiers: "openrouter:test/model,on-device", message: "The model's response was cut off", failedAt: Date(timeIntervalSince1970: 0))

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testPersistsFailuresAcrossInstances() throws {
        try AdScanFailureStore(directory: directory).save(failure, for: "episode")

        XCTAssertEqual(AdScanFailureStore(directory: directory).failure(for: "episode"), failure)
    }

    func testOnlyMatchesTheSameFileAndClassifiers() {
        XCTAssertTrue(failure.matches(audioFileSize: 100, classifiers: "openrouter:test/model,on-device"))
        XCTAssertFalse(failure.matches(audioFileSize: 200, classifiers: "openrouter:test/model,on-device"), "A re-download is tried again")
        XCTAssertFalse(failure.matches(audioFileSize: 100, classifiers: "openrouter:other/model,on-device"), "A different model is tried again")
        XCTAssertFalse(failure.matches(audioFileSize: 100, classifiers: "openrouter:test/model"), "Losing the backup is tried again")
    }

    func testIdentifiesClassifiersByModel() {
        let classifiers: [AdClassifier] = [OpenRouterAdClassifier(apiKey: "key", model: "test/model")]

        XCTAssertEqual(AdSkippingManager.classifiersKey(classifiers), "openrouter:test/model")
        XCTAssertNotEqual(AdSkippingManager.classifiersKey(classifiers), AdSkippingManager.classifiersKey([OpenRouterAdClassifier(apiKey: "key", model: "other/model")]))
    }

    func testRemovesFailures() throws {
        let store = AdScanFailureStore(directory: directory)
        try store.save(failure, for: "kept")
        try store.save(failure, for: "rescanned")
        try store.save(failure, for: "deleted")

        store.remove("rescanned")
        store.removeAll(except: ["kept", "rescanned"])

        XCTAssertNotNil(store.failure(for: "kept"))
        XCTAssertNil(store.failure(for: "rescanned"))
        XCTAssertNil(store.failure(for: "deleted"))
    }

    func testOnlyRemembersFailuresThatWouldHappenAgain() {
        XCTAssertTrue(AdSkippingError.isPermanent(AdSkippingError.classifierFailed("Cut off")))
        XCTAssertTrue(AdSkippingError.isPermanent(AdSkippingError.emptyTranscript))
        XCTAssertTrue(AdSkippingError.isPermanent(AdSkippingError.unsupportedLocale(Locale(identifier: "xx"))))

        XCTAssertFalse(AdSkippingError.isPermanent(AdSkippingError.classifierUnavailable("Rate limited")))
        XCTAssertFalse(AdSkippingError.isPermanent(URLError(.notConnectedToInternet)))
        XCTAssertFalse(AdSkippingError.isPermanent(AdSkippingError.notDownloaded))
        XCTAssertFalse(AdSkippingError.isPermanent(AdSkippingError.noClassifier))
        XCTAssertFalse(AdSkippingError.isPermanent(CocoaError(.fileReadUnknown)), "Unexpected errors aren't remembered")
    }
}

final class AdTranscriptExcerptTests: XCTestCase {
    private let words = [
        TimedWord(start: 0, end: 1, text: "Before"),
        TimedWord(start: 7, end: 8, text: "anyway."),
        TimedWord(start: 9.6, end: 10.2, text: "Brought"),
        TimedWord(start: 10.2, end: 11, text: "to"),
        TimedWord(start: 11, end: 12, text: "you"),
        TimedWord(start: 29, end: 30.6, text: "Acme."),
        TimedWord(start: 31, end: 32, text: "Back"),
        TimedWord(start: 40, end: 41, text: "later")
    ]

    func testTakesTheWordsWhoseMiddleIsInTheAdWithAFewSecondsEitherSide() {
        let ad = AdSpan(start: 10, end: 30, kind: .hostRead, sponsor: "Acme")

        let excerpts = AdSkippingManager.adTranscripts(of: [ad], in: [TranscriptSegment(start: 0, end: 41, text: "", words: words)])

        XCTAssertEqual(excerpts[ad], AdTranscriptExcerpt(before: "anyway. Brought", ad: "to you Acme.", after: "Back"))
    }

    func testUsesWholeLinesWithoutWordTimings() {
        let transcript = [
            TranscriptSegment(start: 0, end: 10, text: "The show."),
            TranscriptSegment(start: 10, end: 20, text: "This episode is brought to you by Acme."),
            TranscriptSegment(start: 20, end: 30, text: "Back to it.")
        ]
        let ad = AdSpan(start: 10, end: 20, kind: .hostRead, sponsor: nil)

        let excerpts = AdSkippingManager.adTranscripts(of: [ad], in: transcript)

        XCTAssertEqual(excerpts[ad]?.ad, "This episode is brought to you by Acme.")
        XCTAssertEqual(excerpts[ad]?.before, "The show.")
        XCTAssertEqual(excerpts[ad]?.after, "", "The next line's middle is too far after the ad")
    }

    func testGivesAnEmptyExcerptForAnAdWithNoWords() {
        let ad = AdSpan(start: 50, end: 70, kind: .inserted, sponsor: nil)

        let excerpts = AdSkippingManager.adTranscripts(of: [ad], in: [TranscriptSegment(start: 0, end: 41, text: "", words: words)])

        XCTAssertEqual(excerpts[ad], AdTranscriptExcerpt(before: "", ad: "", after: ""))
    }
}

final class AdSpanStoreTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testPersistsAnalysesAcrossInstances() throws {
        let analysis = makeAnalysis(uuid: "episode-1")
        try AdSpanStore(directory: directory).save(analysis)

        let store = AdSpanStore(directory: directory)
        XCTAssertEqual(store.analysis(for: "episode-1"), analysis)
        XCTAssertNil(store.analysis(for: "episode-2"))
    }

    func testRemovesAnalyses() throws {
        let store = AdSpanStore(directory: directory)
        try store.save(makeAnalysis(uuid: "episode-1"))

        store.remove("episode-1")

        XCTAssertNil(store.analysis(for: "episode-1"))
        XCTAssertNil(AdSpanStore(directory: directory).analysis(for: "episode-1"))
    }

    func testIgnoresAnalysesFromOtherVersions() throws {
        let analysis = makeAnalysis(uuid: "episode-1", version: EpisodeAdAnalysis.currentVersion + 1)
        try AdSpanStore(directory: directory).save(analysis)

        XCTAssertNil(AdSpanStore(directory: directory).analysis(for: "episode-1"))
    }

    func testOnlyKeepsVersion2AnalysesFoundByOpenRouter() throws {
        let store = AdSpanStore(directory: directory)
        try store.save(makeAnalysis(uuid: "openrouter", version: 2, classifier: "openrouter:test/model"))
        try store.save(makeAnalysis(uuid: "on-device", version: 2, classifier: "on-device"))

        let reloaded = AdSpanStore(directory: directory)
        XCTAssertNotNil(reloaded.analysis(for: "openrouter"))
        XCTAssertNil(reloaded.analysis(for: "on-device"))
    }

    func testDeletesAnalysesOfEpisodesThatArentDownloaded() throws {
        let store = AdSpanStore(directory: directory)
        try store.save(makeAnalysis(uuid: "kept"))
        try store.save(makeAnalysis(uuid: "deleted"))
        _ = store.analysis(for: "deleted")

        store.removeAll(except: ["kept"])

        XCTAssertNotNil(store.analysis(for: "kept"))
        XCTAssertNil(store.analysis(for: "deleted"))
        XCTAssertNil(AdSpanStore(directory: directory).analysis(for: "deleted"))
    }

    func testLeavesTranscriptsAloneWhenDeletingAnalyses() throws {
        let transcripts = TranscriptStore(directory: directory.appendingPathComponent("Transcripts", isDirectory: true))
        try transcripts.save([TranscriptSegment(start: 0, end: 1, text: "Hi.")], for: "kept", audioFileSize: 1, audioDuration: 1)

        AdSpanStore(directory: directory).removeAll(except: [])

        XCTAssertNotNil(transcripts.transcript(for: "kept", audioFileSize: 1))
    }

    private func makeAnalysis(uuid: String, version: Int = EpisodeAdAnalysis.currentVersion, classifier: String = "test") -> EpisodeAdAnalysis {
        EpisodeAdAnalysis(version: version,
                          episodeUuid: uuid,
                          analyzedAt: Date(timeIntervalSinceReferenceDate: 1000),
                          classifier: classifier,
                          audioFileSize: 1234,
                          transcriptSegmentCount: 3,
                          spans: [AdSpan(start: 10, end: 40, kind: .inserted, sponsor: "Acme")])
    }
}

private final class OpenRouterURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let requestHandler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }

        do {
            let (response, data) = try requestHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private extension URLRequest {
    /// URLSession moves the body into a stream before it reaches a URLProtocol
    var bodyData: Data {
        if let httpBody {
            return httpBody
        }

        guard let stream = httpBodyStream else { return Data() }

        var data = Data()
        stream.open()
        defer { stream.close() }
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

final class NetworkBrandingTests: XCTestCase {
    private let classifier = OpenRouterAdClassifier(apiKey: "", model: "")

    /// One word every half a second from `start`, to `end`
    private func words(from start: TimeInterval, to end: TimeInterval) -> [TimedWord] {
        stride(from: start, to: end, by: 0.5).map { TimedWord(start: $0, end: $0 + 0.4, text: "word") }
    }

    private func branding(_ start: TimeInterval, _ end: TimeInterval) -> AdSpan {
        AdSpan(start: start, end: end, kind: .networkBranding, sponsor: "Pushkin")
    }

    func testKeepsBrandingAfterThePreRollAds() {
        // Ads from 0 to 30, "Pushkin" and a sting, then the show
        let ad = AdSpan(start: 0, end: 30, kind: .inserted, sponsor: nil)
        let spans = [ad, branding(31, 33)]
        let words = words(from: 0, to: 30) + [TimedWord(start: 31, end: 31.6, text: "Pushkin.")] + words(from: 34, to: 600)

        let cleaned = classifier.cleanedUp(spans, duration: 600, words: words)

        XCTAssertEqual(cleaned, spans)
    }

    func testKeepsBrandingAtTheEnd() {
        let spans = [branding(590, 594)]
        // The show, then "This is the Guardian." and a sting to the end
        let words = words(from: 0, to: 589) + [TimedWord(start: 590, end: 590.5, text: "This"), TimedWord(start: 590.5, end: 590.8, text: "is"), TimedWord(start: 590.8, end: 591, text: "the"), TimedWord(start: 591, end: 591.6, text: "Guardian.")]

        let cleaned = classifier.cleanedUp(spans, duration: 600, words: words)

        // Nothing is said after it, so it runs on to the end
        XCTAssertEqual(cleaned, [branding(590, 600)])
    }

    func testDropsBrandingInTheMiddleOfTheShow() {
        let spans = [branding(300, 302)]

        XCTAssertEqual(classifier.cleanedUp(spans, duration: 600, words: words(from: 0, to: 600)), [])
    }

    func testStartsBrandingWithNothingSaidBeforeItAtZero() {
        // A sting, then "Pushkin." at 2s, then the show
        let words = [TimedWord(start: 2, end: 2.6, text: "Pushkin.")] + words(from: 5, to: 600)

        XCTAssertEqual(classifier.cleanedUp([branding(2, 3)], duration: 600, words: words), [branding(0, 3)])
    }

    func testDropsBrandingShorterThanASecondOrLongerThan15Seconds() {
        // Near the end, but with a couple of words after it, so it isn't stretched to the end
        let ending = words(from: 0, to: 100) + [TimedWord(start: 101, end: 101.4, text: "Goodbye"), TimedWord(start: 101.5, end: 102, text: "everyone.")]
        XCTAssertEqual(classifier.cleanedUp([branding(100, 100.5)], duration: 103, words: ending), [])
        XCTAssertEqual(classifier.cleanedUp([branding(100, 101)], duration: 103, words: ending), [branding(100, 101)])

        let opening = words(from: 21, to: 600)
        XCTAssertEqual(classifier.cleanedUp([branding(0, 20)], duration: 600, words: opening), [])
    }

    func testLeavesShortBrandingForLaterBeforeItsEdgesArePlaced() {
        // The transcript line for one word can be shorter than the ident and its sting
        XCTAssertEqual(classifier.cleanedUp([branding(0.2, 0.8)], duration: 600), [branding(0.2, 0.8)])
    }

    func testSkipsAShortIdentAtTheStart() {
        let ident = branding(0, 1.6)
        let kinds = Set(AdSpan.Kind.allCases)

        XCTAssertEqual(AdSkippingManager.adSkip(in: [ident], at: 0, skipping: kinds, restored: [])?.end, 1.6)
        // Even by the first progress tick
        XCTAssertEqual(AdSkippingManager.adSkip(in: [ident], at: 1, skipping: kinds, restored: [])?.end, 1.6)
        // The last moment of a longer ad still isn't worth skipping
        XCTAssertNil(AdSkippingManager.adSkip(in: [AdSpan(start: 0, end: 30, kind: .inserted, sponsor: nil)], at: 29.5, skipping: kinds, restored: []))
    }

    func testDoesntCountBrandingAsAnAdBreak() {
        let ads = [branding(0, 3), AdSpan(start: 300, end: 330, kind: .inserted, sponsor: nil), branding(590, 600)]

        XCTAssertEqual(EpisodeAdAnalysis.breakCount(ads), 1)
    }

    func testSkipsBrandingForListenersWhoHadAlreadyChosenKinds() throws {
        let suiteName = "NetworkBrandingTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AdSkippingManager.loadSkippedKinds(from: defaults), Set(AdSpan.Kind.allCases))

        // Chosen before network branding was a kind
        defaults.set(["host_read", "inserted"], forKey: "AdSkippingSkippedKinds")
        XCTAssertEqual(AdSkippingManager.loadSkippedKinds(from: defaults), [.hostRead, .inserted, .networkBranding, .outroCredits])

        // Turned off since
        defaults.set(AdSpan.Kind.allCases.map(\.rawValue), forKey: "AdSkippingKnownKinds")
        XCTAssertEqual(AdSkippingManager.loadSkippedKinds(from: defaults), [.hostRead, .inserted])
    }

    func testKeepsUsingOlderAnalysesUntilTheyreScannedAgain() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let old = EpisodeAdAnalysis(version: 3, episodeUuid: "old", analyzedAt: Date(), classifier: "openrouter:test/model", audioFileSize: 1, transcriptSegmentCount: 1, spans: [AdSpan(start: 10, end: 40, kind: .inserted, sponsor: nil)])
        try AdSpanStore(directory: directory).save(old)

        let reloaded = try XCTUnwrap(AdSpanStore(directory: directory).analysis(for: "old"))
        XCTAssertEqual(reloaded.spans, old.spans)
        XCTAssertTrue(reloaded.isDueRescan)

        let current = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "new", analyzedAt: Date(), classifier: "openrouter:test/model", audioFileSize: 1, transcriptSegmentCount: 1, spans: [])
        XCTAssertFalse(current.isDueRescan)
    }
}

final class AdSkipForwardTests: XCTestCase {
    private let selfPromo = AdSpan(start: 100, end: 130, kind: .selfPromo, sponsor: nil)
    private let inserted = AdSpan(start: 132, end: 162, kind: .inserted, sponsor: nil)
    private let allButSelfPromo = Set(AdSpan.Kind.allCases).subtracting([.selfPromo])

    private func analysis(_ spans: [AdSpan], isSuspect: Bool = false) -> EpisodeAdAnalysis {
        var analysis = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "e", analyzedAt: Date(), classifier: "openrouter:test/model", audioFileSize: 1, transcriptSegmentCount: 1, spans: spans)
        analysis.isSuspect = isSuspect
        return analysis
    }

    func testSkipsToTheEndOfAnAdWhoseKindIsSwitchedOff() {
        XCTAssertEqual(AdSkippingManager.skipForwardTarget(in: analysis([selfPromo]), at: 105, skipping: allButSelfPromo, restored: [], duration: 600), 130)
    }

    func testSkipsToTheEndOfAnUnzappedAd() {
        let kinds = Set(AdSpan.Kind.allCases)

        XCTAssertEqual(AdSkippingManager.skipForwardTarget(in: analysis([inserted]), at: 140, skipping: kinds, restored: [inserted], duration: 600), 162)
        // One that's being zapped is left to the zapping
        XCTAssertNil(AdSkippingManager.skipForwardTarget(in: analysis([inserted]), at: 140, skipping: kinds, restored: [], duration: 600))
    }

    func testSkipsTheRestOfTheBreak() {
        // Self-promotion that's let play, then an ad that would be zapped, 2s later
        let later = AdSpan(start: 300, end: 330, kind: .inserted, sponsor: nil)

        XCTAssertEqual(AdSkippingManager.skipForwardTarget(in: analysis([later, inserted, selfPromo]), at: 105, skipping: allButSelfPromo, restored: [], duration: 600), 162)
    }

    func testSkipsToTheEndEvenWhenItsAMomentAway() {
        XCTAssertEqual(AdSkippingManager.skipForwardTarget(in: analysis([selfPromo]), at: 129.5, skipping: allButSelfPromo, restored: [], duration: 600), 130)
    }

    func testSkipsTheUsualAmountWhenTheAdsLookWrong() {
        XCTAssertNil(AdSkippingManager.skipForwardTarget(in: analysis([selfPromo], isSuspect: true), at: 105, skipping: allButSelfPromo, restored: [], duration: 600))
    }

    func testSkipsTheUsualAmountOutsideAnAd() {
        XCTAssertNil(AdSkippingManager.skipForwardTarget(in: analysis([selfPromo]), at: 90, skipping: allButSelfPromo, restored: [], duration: 600))
    }

    func testStopsAtTheEndOfTheEpisode() {
        XCTAssertEqual(AdSkippingManager.skipForwardTarget(in: analysis([selfPromo]), at: 105, skipping: allButSelfPromo, restored: [], duration: 120), 120)
    }
}

final class AdDataRetentionTests: XCTestCase {
    private var directory: URL!
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let hour: TimeInterval = 60 * 60

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testKeepsDataForADayAfterTheDownloadIsRemoved() {
        let retention = AdDataRetention(directory: directory)

        XCTAssertEqual(retention.keptEpisodes(downloaded: ["downloaded"], withData: ["downloaded", "removed"], now: start), ["downloaded", "removed"])
        XCTAssertEqual(retention.removedAt("removed"), start)
        XCTAssertNil(retention.removedAt("downloaded"))

        XCTAssertEqual(retention.keptEpisodes(downloaded: ["downloaded"], withData: ["downloaded", "removed"], now: start + 23 * hour), ["downloaded", "removed"])
        XCTAssertEqual(retention.keptEpisodes(downloaded: ["downloaded"], withData: ["downloaded", "removed"], now: start + 24 * hour), ["downloaded"])
        XCTAssertNil(retention.removedAt("removed"))
    }

    func testMeasuresTheDayFromWhenTheDownloadWasRemoved() {
        let retention = AdDataRetention(directory: directory)
        retention.recordRemoved("removed", at: start)
        // Noticed again later, which doesn't move it
        retention.recordRemoved("removed", at: start + 20 * hour)

        // The first cleanup since is 20 hours later, but the day still runs from the removal
        XCTAssertEqual(retention.keptEpisodes(downloaded: [], withData: ["removed"], now: start + 20 * hour), ["removed"])
        XCTAssertEqual(retention.keptEpisodes(downloaded: [], withData: ["removed"], now: start + 24 * hour + 1), [])
    }

    func testRemembersRemovalsAcrossLaunches() {
        AdDataRetention(directory: directory).recordRemoved("removed", at: start)

        XCTAssertEqual(AdDataRetention(directory: directory).removedAt("removed"), start)
    }

    func testDownloadingAgainStopsTheDataBeingRemoved() {
        let retention = AdDataRetention(directory: directory)
        retention.recordRemoved("episode", at: start)

        XCTAssertEqual(retention.keptEpisodes(downloaded: ["episode"], withData: ["episode"], now: start + 30 * hour), ["episode"])
        XCTAssertNil(retention.removedAt("episode"))

        retention.recordRemoved("other", at: start)
        retention.clear("other")
        XCTAssertNil(AdDataRetention(directory: directory).removedAt("other"))
    }

    @MainActor
    func testShowsAnalysesOfEpisodesRemovedInTheLastDay() throws {
        let store = AdSpanStore(directory: directory)
        let retention = AdDataRetention(directory: directory)
        let manager = AdSkippingManager(store: store, retention: retention)
        let episode = Episode()
        episode.uuid = "removed"
        let analysis = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "removed", analyzedAt: start, classifier: "openrouter:test/model", audioFileSize: 1234, transcriptSegmentCount: 1, spans: [AdSpan(start: 10, end: 40, kind: .inserted, sponsor: nil)])
        try store.save(analysis)
        retention.recordRemoved("removed", at: start)

        XCTAssertEqual(manager.viewableAnalysis(for: episode, now: start + 23 * hour), analysis)
        XCTAssertNil(manager.viewableAnalysis(for: episode, now: start + 24 * hour))
        // Never zapped, since there's no download for its times to line up with
        XCTAssertNil(manager.currentAnalysis(for: episode))
    }

    @MainActor
    func testReadsTheWordsOfAdsInARemovedDownload() async throws {
        let transcripts = TranscriptStore(directory: directory.appendingPathComponent("Transcripts", isDirectory: true))
        let manager = AdSkippingManager(store: AdSpanStore(directory: directory), transcriptStore: transcripts, retention: AdDataRetention(directory: directory))
        let words = [TimedWord(start: 10, end: 11, text: "Buy"), TimedWord(start: 11, end: 12, text: "Acme.")]
        try transcripts.save([TranscriptSegment(start: 10, end: 12, text: "Buy Acme.", words: words)], for: "removed", audioFileSize: 1234, audioDuration: 60)
        let ad = AdSpan(start: 10, end: 20, kind: .inserted, sponsor: nil)
        let analysis = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "removed", analyzedAt: start, classifier: "openrouter:test/model", audioFileSize: 1234, transcriptSegmentCount: 1, spans: [ad])

        let excerpts = await manager.adTranscripts(for: analysis)

        XCTAssertEqual(excerpts?[ad]?.ad, "Buy Acme.")
    }
}

final class OutroCreditsTests: XCTestCase {
    private let classifier = OpenRouterAdClassifier(apiKey: "", model: "")

    /// One word every half a second from `start`, to `end`
    private func words(from start: TimeInterval, to end: TimeInterval) -> [TimedWord] {
        stride(from: start, to: end, by: 0.5).map { TimedWord(start: $0, end: $0 + 0.4, text: "word") }
    }

    private func credits(_ start: TimeInterval, _ end: TimeInterval) -> AdSpan {
        AdSpan(start: start, end: end, kind: .outroCredits, sponsor: nil)
    }

    func testKeepsCreditsAtTheEndAndRunsThemToTheEnd() {
        // The show, then the credits, then a little music to the end
        let words = words(from: 0, to: 590)

        XCTAssertEqual(classifier.cleanedUp([credits(560, 590)], duration: 600, words: words), [credits(560, 600)])
    }

    func testKeepsCreditsBeforeTheAdsAndBrandingAtTheEnd() {
        let ad = AdSpan(start: 561, end: 590, kind: .inserted, sponsor: nil)
        let branding = AdSpan(start: 591, end: 594, kind: .networkBranding, sponsor: "Pushkin")
        let spans = [credits(530, 560), ad, branding]
        let words = words(from: 0, to: 590) + [TimedWord(start: 591, end: 591.6, text: "Pushkin.")]

        let cleaned = classifier.cleanedUp(spans, duration: 600, words: words)

        // The ident has nothing after it, so it runs on to the end
        XCTAssertEqual(cleaned, [credits(530, 560), ad, AdSpan(start: 591, end: 600, kind: .networkBranding, sponsor: "Pushkin")])
    }

    func testDropsCreditsInTheMiddleOfTheShow() {
        XCTAssertEqual(classifier.cleanedUp([credits(300, 330)], duration: 600, words: words(from: 0, to: 600)), [])
    }

    func testDropsCreditsWithMoreThanAFewWordsOfTheShowAfterThem() {
        // Four words after
        let words = words(from: 0, to: 590) + [TimedWord(start: 591, end: 591.4, text: "One"), TimedWord(start: 592, end: 592.4, text: "more"), TimedWord(start: 593, end: 593.4, text: "thing,"), TimedWord(start: 594, end: 594.4, text: "listeners.")]
        XCTAssertEqual(classifier.cleanedUp([credits(560, 590)], duration: 600, words: words), [])

        // Three are fine, and as there are words after it, it isn't stretched to the end
        XCTAssertEqual(classifier.cleanedUp([credits(560, 590)], duration: 600, words: Array(words.dropLast())), [credits(560, 590)])
    }

    func testDropsCreditsShorterThanFiveSeconds() {
        let words = words(from: 0, to: 595) + [TimedWord(start: 596, end: 596.4, text: "Bye.")]

        XCTAssertEqual(classifier.cleanedUp([credits(590, 594)], duration: 600, words: words), [])
        XCTAssertEqual(classifier.cleanedUp([credits(590, 595)], duration: 600, words: words), [credits(590, 595)])
    }

    func testDoesntCountCreditsAsAnAdBreak() {
        let ads = [AdSpan(start: 300, end: 330, kind: .inserted, sponsor: nil), credits(560, 600)]

        XCTAssertEqual(EpisodeAdAnalysis.breakCount(ads), 1)
    }

    func testSkipsCreditsForListenersWhoHadAlreadyChosenKinds() throws {
        let suiteName = "OutroCreditsTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Chosen when network branding was the newest kind
        defaults.set(["host_read", "network_branding"], forKey: "AdSkippingSkippedKinds")
        defaults.set(["host_read", "inserted", "cross_promo", "self_promo", "network_branding"], forKey: "AdSkippingKnownKinds")

        XCTAssertEqual(AdSkippingManager.loadSkippedKinds(from: defaults), [.hostRead, .networkBranding, .outroCredits])
    }

    func testAsksForOutroCredits() {
        XCTAssertTrue(AdClassifierPrompt.instructions.contains("outro_credits: the closing credits"))
        XCTAssertTrue(AdClassifierPrompt.boundaryInstructions.contains("Outro credits start at the first word of the credits"))
        XCTAssertTrue(AdSpan.Kind.allCases.map(\.rawValue).contains("outro_credits"))
    }
}

final class AdZappingActivityTests: XCTestCase {
    func testListsDownloadingEpisodesWithTheDownloadedOnes() {
        let listed = AdSkippingManager.listedEpisodes(downloading: ["downloading"], downloaded: ["new", "old"], upNext: ["old"])

        // Up Next first, then what's downloading, then the rest
        XCTAssertEqual(listed, ["old", "downloading", "new"])
    }

    func testListsAnEpisodeOnce() {
        XCTAssertEqual(AdSkippingManager.listedEpisodes(downloading: ["episode"], downloaded: ["episode"], upNext: []), ["episode"])
    }

    func testShowsWhatTheScanIsDoingInUpNext() {
        let started = Date(timeIntervalSinceReferenceDate: 1000)
        XCTAssertEqual(AdSkippingManager.scanActivity(for: .transcribing(progress: nil, timeLeft: nil)), .transcribing(progress: nil))
        XCTAssertEqual(AdSkippingManager.scanActivity(for: .transcribing(progress: 0.4, timeLeft: 60)), .transcribing(progress: 0.4))
        XCTAssertEqual(AdSkippingManager.scanActivity(for: .classifying, findingAdsSince: started), .findingAds(since: started))

        let idle: [AdSkippingManager.Status?] = [nil, .queued, .finished(adCount: 2, classifier: "openrouter"), .failed("No network"), .waitingForUpNext, .waitingForPower]
        for status in idle {
            XCTAssertNil(AdSkippingManager.scanActivity(for: status))
        }
    }
}

final class TouchingAdsTests: XCTestCase {
    private let classifier = OpenRouterAdClassifier(apiKey: "", model: "")

    func testKeepsTouchingAdsOfDifferentKindsApart() {
        let selfPromo = AdSpan(start: 100, end: 130, kind: .selfPromo, sponsor: nil)
        let hostRead = AdSpan(start: 130, end: 160, kind: .hostRead, sponsor: "Acme")

        let cleaned = classifier.cleanedUp([selfPromo, hostRead], duration: 600)

        XCTAssertEqual(cleaned, [selfPromo, hostRead])
        // With self-promotion switched off, the sponsor read is still zapped
        let allButSelfPromo = Set(AdSpan.Kind.allCases).subtracting([.selfPromo])
        XCTAssertNil(AdSkippingManager.adSkip(in: cleaned, at: 110, skipping: allButSelfPromo, restored: []))
        XCTAssertEqual(AdSkippingManager.adSkip(in: cleaned, at: 140, skipping: allButSelfPromo, restored: [])?.spans, [hostRead])
        // And with both on, they're skipped in one go
        XCTAssertEqual(AdSkippingManager.adSkip(in: cleaned, at: 110, skipping: Set(AdSpan.Kind.allCases), restored: [])?.end, 160)
    }

    func testKeepsCreditsApartFromTheAdTouchingThem() {
        let credits = AdSpan(start: 530, end: 560, kind: .outroCredits, sponsor: nil)
        let ad = AdSpan(start: 560, end: 590, kind: .inserted, sponsor: nil)
        let words = stride(from: 0.0, to: 590, by: 0.5).map { TimedWord(start: $0, end: $0 + 0.4, text: "word") }

        XCTAssertEqual(classifier.cleanedUp([credits, ad], duration: 600, words: words), [credits, ad])
    }

    func testStillMergesOverlappingAds() {
        let spans = [AdSpan(start: 0, end: 30, kind: .inserted, sponsor: "Acme"), AdSpan(start: 20, end: 50, kind: .hostRead, sponsor: nil)]

        XCTAssertEqual(classifier.cleanedUp(spans, duration: 600), [AdSpan(start: 0, end: 50, kind: .inserted, sponsor: "Acme")])
    }
}

final class BreakAnnouncementPromptTests: XCTestCase {
    func testLeavesBreakAnnouncementsWithTheShow() {
        XCTAssertTrue(AdClassifierPrompt.instructions.contains("The show's own announcements of a break belong to the show, not the ad"))
        XCTAssertTrue(AdClassifierPrompt.boundaryInstructions.contains("The show's own announcements of a break are not part of"))
        XCTAssertFalse(AdClassifierPrompt.instructions.contains("including lead-ins like \"we'll be right back\""))
    }
}

final class AdActivityDetailTests: XCTestCase {
    func testShowsHowMuchIsTranscribed() {
        let detail = AdSkippingManager.scanActivityDetail(.transcribing(progress: 0.43), now: Date())
        XCTAssertEqual(detail, 0.43.localized(.percent))
        XCTAssertNil(AdSkippingManager.scanActivityDetail(.transcribing(progress: nil), now: Date()))
    }

    func testShowsHowLongFindingTheAdsHasTaken() throws {
        let started = Date(timeIntervalSinceReferenceDate: 1000)
        let detail = try XCTUnwrap(AdSkippingManager.scanActivityDetail(.findingAds(since: started), now: started + 12.6))
        XCTAssertTrue(detail.contains("12"), detail)
        let longer = try XCTUnwrap(AdSkippingManager.scanActivityDetail(.findingAds(since: started), now: started + 75))
        XCTAssertTrue(longer.contains("1") && longer.contains("15"), longer)
        XCTAssertNil(AdSkippingManager.scanActivityDetail(.findingAds(since: nil), now: started))
    }
}

final class AdZappingStringsTests: XCTestCase {
    func testReadsTheAdZappingStringsFromTheirOwnTable() {
        XCTAssertEqual(Bundle.main.localizedString(forKey: "ad_skipping_title", value: "missing", table: "AdZapping"), "Ad Zapping")
        XCTAssertEqual(L10n.adSkippingStatusDownloadingProgress("43%"), "Downloading… 43%")
    }
}

final class AdZapSoundTakesTests: XCTestCase {
    func testHasSeveralSqueakyTakesAndShortOnes() {
        XCTAssertEqual(AdZapSoundPlayer.takes.count, 4)
        XCTAssertEqual(AdZapSoundPlayer.shortTakes.count, 3)
        XCTAssertTrue(AdZapSoundPlayer.shortTakes.allSatisfy { $0.lastPathComponent.contains("-short-") })
        XCTAssertFalse(AdZapSoundPlayer.takes.contains { $0.lastPathComponent.contains("-short-") })
    }

    func testUsesShortSoundsAtTheStartAndEndOfAnEpisode() {
        // An ident from the very start, and credits that run to the end
        XCTAssertTrue(AdZapPlayback.isAtEpisodeEdge(skipFrom: 0, to: 4, duration: 1800))
        XCTAssertTrue(AdZapPlayback.isAtEpisodeEdge(skipFrom: 1700, to: 1799.6, duration: 1800))
        // A mid-roll
        XCTAssertFalse(AdZapPlayback.isAtEpisodeEdge(skipFrom: 900, to: 960, duration: 1800))
    }
}

final class WordlessGapTests: XCTestCase {
    private let first = AdSpan(start: 100, end: 130, kind: .inserted, sponsor: nil)
    private let second = AdSpan(start: 160, end: 190, kind: .hostRead, sponsor: nil)
    private let allKinds = Set(AdSpan.Kind.allCases)

    private func line(_ start: TimeInterval, _ end: TimeInterval, _ text: String = "Words.") -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, text: text, words: [TimedWord(start: start, end: end, text: text)])
    }

    func testFindsAGapWithNothingSaidBetweenTwoAds() {
        // The show, the first ad, 30 seconds of music, the second ad, the show
        let transcript = [line(90, 99), line(100, 129), line(161, 189), line(195, 200)]

        XCTAssertEqual(WordlessGap.between([second, first], transcript: transcript), [WordlessGap(start: 130, end: 160)])
    }

    func testIgnoresAGapWithAnythingSaidInIt() {
        XCTAssertEqual(WordlessGap.between([first, second], transcript: [line(140, 141, "Hi.")]), [])
        // A line without word timings counts as said all the way through
        XCTAssertEqual(WordlessGap.between([first, second], transcript: [TranscriptSegment(start: 125, end: 165, text: "Hello and welcome back.")]), [])
    }

    func testOnlyLooksBetweenTwoAds() {
        // Music before the first ad and after the last isn't between two ads
        let gaps = WordlessGap.between([first, second], transcript: [line(0, 50), line(250, 300)])
        XCTAssertEqual(gaps, [WordlessGap(start: 130, end: 160)])
    }

    func testSkipsTheGapWithTheAdsEitherSide() {
        let gaps = [WordlessGap(start: 130, end: 160)]

        XCTAssertEqual(AdSkippingManager.adSkip(in: [first, second], at: 105, skipping: allKinds, restored: [], wordlessGaps: gaps)?.end, 190)
        // Without the gap, they're too far apart to be one break
        XCTAssertEqual(AdSkippingManager.adSkip(in: [first, second], at: 105, skipping: allKinds, restored: [])?.end, 130)
    }

    func testPlaysTheGapWhenTheAdAfterItIsPlaying() {
        let gaps = [WordlessGap(start: 130, end: 160)]

        // Its kind is switched off
        XCTAssertEqual(AdSkippingManager.adSkip(in: [first, second], at: 105, skipping: [.inserted], restored: [], wordlessGaps: gaps)?.end, 130)
        // It's been un-zapped
        XCTAssertEqual(AdSkippingManager.adSkip(in: [first, second], at: 105, skipping: allKinds, restored: [second], wordlessGaps: gaps)?.end, 130)
    }

    func testSkippingForwardInAPlayingAdGoesOverTheGap() {
        var analysis = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "e", analyzedAt: Date(), classifier: "openrouter:test/model", audioFileSize: 1, transcriptSegmentCount: 1, spans: [first, second])
        analysis.wordlessGaps = [WordlessGap(start: 130, end: 160)]

        XCTAssertEqual(AdSkippingManager.skipForwardTarget(in: analysis, at: 105, skipping: [], restored: [], duration: 600), 190)
    }

    func testReadsScansFromBeforeGapsWereLookedFor() throws {
        let analysis = EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion, episodeUuid: "e", analyzedAt: Date(timeIntervalSinceReferenceDate: 0), classifier: "openrouter:test/model", audioFileSize: 1, transcriptSegmentCount: 1, spans: [first])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(analysis)) as? [String: Any])
        json.removeValue(forKey: "wordlessGaps")

        let decoded = try JSONDecoder().decode(EpisodeAdAnalysis.self, from: JSONSerialization.data(withJSONObject: json))

        XCTAssertNil(decoded.wordlessGaps)
        XCTAssertEqual(decoded.spans, [first])
    }
}

final class AdActivityIndicatorLayoutTests: XCTestCase {
    func testSitsAtTheLeftWithTheRowsTextStraightAfterIt() {
        // Laid out like an Up Next row: the spinner, the downloaded tick, then the row's text taking the spare width
        let spinner = UIActivityIndicatorView()
        let downloaded = UIImageView()
        let info = UILabel()
        info.text = "32 minutes left"
        info.setContentHuggingPriority(UILayoutPriority(251), for: .horizontal)
        let row = UIStackView(arrangedSubviews: [spinner, downloaded, info])
        row.spacing = 8
        row.frame = CGRect(x: 0, y: 0, width: 320, height: 16)
        let indicator = AdActivityIndicatorView(beside: downloaded, spinner: spinner, onChange: {})

        indicator.show(.transcribing(progress: 0.43))
        row.layoutIfNeeded()

        XCTAssertEqual(indicator.frame.width, indicator.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width, accuracy: 1)
        XCTAssertEqual(info.frame.minX, indicator.frame.maxX + row.spacing, accuracy: 1)
    }
}

final class UpNextTickTests: XCTestCase {
    func testFollowsTheScan() {
        XCTAssertEqual(AdSkippingManager.scanProgress(transcribes: true, findsAds: true, hasTranscript: false, hasAnalysis: false), .downloaded)
        XCTAssertEqual(AdSkippingManager.scanProgress(transcribes: true, findsAds: true, hasTranscript: true, hasAnalysis: false), .transcribed)
        XCTAssertEqual(AdSkippingManager.scanProgress(transcribes: true, findsAds: true, hasTranscript: true, hasAnalysis: true), .adsFound)
    }

    func testLeavesPodcastsThatArentTranscribedAlone() {
        XCTAssertNil(AdSkippingManager.scanProgress(transcribes: false, findsAds: false, hasTranscript: true, hasAnalysis: true))
    }

    func testIsDoneOnceTranscribedWhenAdsArentFound() {
        XCTAssertEqual(AdSkippingManager.scanProgress(transcribes: true, findsAds: false, hasTranscript: false, hasAnalysis: false), .downloaded)
        XCTAssertNil(AdSkippingManager.scanProgress(transcribes: true, findsAds: false, hasTranscript: true, hasAnalysis: false), "Nothing's left to do, so the usual green tick")
        XCTAssertNil(AdSkippingManager.scanProgress(transcribes: true, findsAds: false, hasTranscript: true, hasAnalysis: true), "An older scan isn't used")
    }

    func testColoursTheTick() {
        let tick = UIImageView(image: UIImage(systemName: "checkmark"))
        let usual = tick.image
        let row = UIStackView(arrangedSubviews: [tick])
        let indicator = AdActivityIndicatorView(beside: tick, spinner: UIActivityIndicatorView(), onChange: {})
        XCTAssertEqual(row.arrangedSubviews.count, 2)

        indicator.colourTick(.downloaded)
        XCTAssertEqual(tick.tintColor, .systemRed)
        XCTAssertEqual(tick.image?.renderingMode, .alwaysTemplate)

        indicator.colourTick(.transcribed)
        XCTAssertEqual(tick.tintColor, .systemOrange)

        indicator.colourTick(.adsFound)
        XCTAssertEqual(tick.image, usual)

        indicator.colourTick(.downloaded)
        indicator.colourTick(nil)
        XCTAssertEqual(tick.image, usual)
    }
}

final class ImminentEpisodesTests: XCTestCase {
    func testIsThePlayingEpisodeAndTheNextOneUp() {
        XCTAssertEqual(AdSkippingManager.imminentEpisodes(nowPlaying: "playing", upNext: ["next", "later"]), ["playing", "next"])
    }

    func testIsTheFirstTwoUpWhenNothingIsPlaying() {
        XCTAssertEqual(AdSkippingManager.imminentEpisodes(nowPlaying: nil, upNext: ["first", "second", "third"]), ["first", "second"])
    }

    func testIgnoresTheQueueRepeatingThePlayingEpisode() {
        XCTAssertEqual(AdSkippingManager.imminentEpisodes(nowPlaying: "playing", upNext: ["playing", "next", "later"]), ["playing", "next"])
    }

    func testScansThemWhateverThePhonesState() {
        let hot = AdSkippingManager.ScanConditions(isCharging: false, isLowPowerMode: true, isHot: true)
        XCTAssertEqual(AdSkippingManager.scanPlan(requested: true, inDetectionWindow: true, hasTranscript: false, conditions: hot), .full)
    }
}
