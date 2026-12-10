import Foundation
import os
import XCTest
@testable import podcasts

final class EarlyAdScanTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    // MARK: - When it fires

    func testStartsOnceWhenThreeMinutesAreTranscribed() async throws {
        let started = OSAllocatedUnfairLock(initialState: [[TranscriptSegment]]())
        let trigger = EarlyAdScanTrigger { transcriptSoFar in
            started.withLock { $0.append(transcriptSoFar) }
        }

        // A ten minute episode, finished a line every 30 seconds
        let transcriber = FakeTranscriber(lines: Self.lines(every: 30, until: 600))
        let transcript = try await transcriber.transcribe(fileURL: URL(fileURLWithPath: "/episode.mp3"), locale: Locale(identifier: "en_AU"), transcriptSoFar: trigger.transcriptGrew) { _ in }

        let scans = started.withLock { $0 }
        XCTAssertEqual(scans.count, 1, "Only one early scan per transcription")
        XCTAssertEqual(scans.first?.last?.end, 180, "Started as soon as the transcript reached three minutes")
        XCTAssertEqual(scans.first, Array(transcript.prefix(6)), "With the transcript so far")
    }

    func testNeverStartsForAnEpisodeUnderThreeMinutes() async throws {
        let started = OSAllocatedUnfairLock(initialState: 0)
        let trigger = EarlyAdScanTrigger { _ in
            started.withLock { $0 += 1 }
        }

        let transcriber = FakeTranscriber(lines: Self.lines(every: 30, until: 150))
        _ = try await transcriber.transcribe(fileURL: URL(fileURLWithPath: "/episode.mp3"), locale: Locale(identifier: "en_AU"), transcriptSoFar: trigger.transcriptGrew) { _ in }

        XCTAssertEqual(started.withLock { $0 }, 0, "A short episode just has the usual scan")
        XCTAssertFalse(EarlyAdScan.isDue([]))
    }

    func testOnlyScansEarlyWhenTheAdsAreDueToBeFound() {
        XCTAssertTrue(EarlyAdScan.findsAdsOnceTranscribed(plan: .full, findsAds: true))
        XCTAssertFalse(EarlyAdScan.findsAdsOnceTranscribed(plan: .full, findsAds: false), "A podcast that's only transcribed isn't scanned early")
        XCTAssertFalse(EarlyAdScan.findsAdsOnceTranscribed(plan: .transcribeOnly, findsAds: true), "A download transcribed ahead of time waits for Up Next")
        XCTAssertFalse(EarlyAdScan.findsAdsOnceTranscribed(plan: .waitingForUpNext, findsAds: true))
    }

    func testSkippedWhenOnlyTheOnDeviceModelIsAvailable() {
        XCTAssertTrue(EarlyAdScan.classifiers(from: [OnDeviceClassifier()]).isEmpty, "The on-device model takes turns with transcribing")

        let remote = RemoteClassifier()
        XCTAssertEqual(EarlyAdScan.classifiers(from: [remote, OnDeviceClassifier()]).map(\.identifier), [remote.identifier])
    }

    // MARK: - Provisional results

    func testAnEarlyResultIsZappedButDoesntCountAsScanned() {
        let early = makeAnalysis(transcribedUntil: 180)
        XCTAssertTrue(early.isProvisional)
        XCTAssertFalse(EpisodeAdAnalysis.countsAsScanned(early), "The full scan still runs")
        XCTAssertEqual(AdSkippingManager.scanProgress(transcribes: true, findsAds: true, hasTranscript: false, hasAnalysis: EpisodeAdAnalysis.countsAsScanned(early)), .downloaded,
                       "The tick doesn't show the ads as found")

        let full = makeAnalysis(transcribedUntil: nil)
        XCTAssertFalse(full.isProvisional)
        XCTAssertTrue(EpisodeAdAnalysis.countsAsScanned(full))
        XCTAssertFalse(EpisodeAdAnalysis.countsAsScanned(nil))

        let ad = early.spans[0]
        XCTAssertEqual(AdSkippingManager.adSkip(in: early.spans, at: ad.start + 1, skipping: Set(AdSpan.Kind.allCases), restored: [])?.end, ad.end, "Its ads are zapped")
    }

    func testTheFullScanReplacesTheEarlyResult() throws {
        let store = AdSpanStore(directory: directory)
        let early = makeAnalysis(transcribedUntil: 180)
        try store.save(early)
        XCTAssertEqual(AdSpanStore(directory: directory).analysis(for: "episode"), early, "Kept if transcribing fails")

        XCTAssertTrue(EarlyAdScan.canReplace(nil, audioFileSize: 1234))
        XCTAssertTrue(EarlyAdScan.canReplace(early, audioFileSize: 1234))

        let full = makeAnalysis(transcribedUntil: nil, spans: [AdSpan(start: 0, end: 50, kind: .inserted, sponsor: nil), AdSpan(start: 900, end: 960, kind: .hostRead, sponsor: nil)])
        try store.save(full)
        XCTAssertEqual(store.analysis(for: "episode"), full, "Replaced completely")
        XCTAssertFalse(EarlyAdScan.canReplace(store.analysis(for: "episode"), audioFileSize: 1234), "An early scan that finishes late doesn't save over the full one")
        XCTAssertTrue(EarlyAdScan.canReplace(store.analysis(for: "episode"), audioFileSize: 999), "A new download's early scan replaces the old download's")
    }

    func testAnalysesFromBeforeEarlyScansAreFull() throws {
        let json = """
        {"version":5,"episodeUuid":"episode","analyzedAt":0,"classifier":"test","audioFileSize":1234,"transcriptSegmentCount":3,"spans":[],"isSuspect":false}
        """
        let analysis = try JSONDecoder().decode(EpisodeAdAnalysis.self, from: Data(json.utf8))
        XCTAssertFalse(analysis.isProvisional)
    }

    func testTheLooksWrongRuleIsJudgedAgainstTheWholeEpisode() {
        // Two minutes of ads is most of the first three minutes, but nothing like 40% of an hour
        let spans = [AdSpan(start: 0, end: 120, kind: .inserted, sponsor: nil)]
        XCTAssertTrue(EpisodeAdAnalysis.looksWrong(spans, duration: 180))
        XCTAssertFalse(EpisodeAdAnalysis.looksWrong(spans, duration: 3600))
    }

    func testDropsBrandingAndCreditsStretchedPastTheTranscript() {
        let preRoll = AdSpan(start: 0, end: 30, kind: .inserted, sponsor: nil)
        let ident = AdSpan(start: 30, end: 33, kind: .networkBranding, sponsor: nil)
        // With no words after it in the transcript so far, it's stretched on to the end of the episode
        let stretchedIdent = AdSpan(start: 170, end: 3600, kind: .networkBranding, sponsor: nil)
        let stretchedCredits = AdSpan(start: 172, end: 3600, kind: .outroCredits, sponsor: nil)
        let lastAd = AdSpan(start: 150, end: 182, kind: .hostRead, sponsor: nil)

        XCTAssertEqual(EarlyAdScan.placed([preRoll, ident, lastAd, stretchedIdent, stretchedCredits], transcribedUntil: 180), [preRoll, ident, lastAd])
    }

    func testUnzappedAdsStayUnzappedWhenTheFullScanArrives() {
        let unzapped = AdSpan(start: 0, end: 45, kind: .inserted, sponsor: nil)
        let full = [AdSpan(start: 0, end: 48, kind: .inserted, sponsor: nil), AdSpan(start: 900, end: 960, kind: .hostRead, sponsor: nil)]

        XCTAssertEqual(EarlyAdScan.carriedOverRestorations([unzapped], to: full), [full[0]])
        XCTAssertEqual(EarlyAdScan.carriedOverRestorations([], to: full), [])
    }

    // MARK: - Helpers

    private func makeAnalysis(transcribedUntil: TimeInterval?, spans: [AdSpan] = [AdSpan(start: 0, end: 45, kind: .inserted, sponsor: "Acme")]) -> EpisodeAdAnalysis {
        EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion,
                          episodeUuid: "episode",
                          analyzedAt: Date(timeIntervalSinceReferenceDate: 1000),
                          classifier: "test",
                          audioFileSize: 1234,
                          transcriptSegmentCount: 6,
                          spans: spans,
                          transcribedUntil: transcribedUntil)
    }

    private static func lines(every length: TimeInterval, until end: TimeInterval) -> [TranscriptSegment] {
        stride(from: 0, to: end, by: length).map { TranscriptSegment(start: $0, end: $0 + length, text: "Line at \(Int($0))") }
    }

    /// Finishes one line at a time, telling the listener each time, like `SpeechAnalyzerTranscriber`
    private struct FakeTranscriber: EpisodeTranscriber {
        let lines: [TranscriptSegment]

        func transcribe(fileURL: URL, locale: Locale, transcriptSoFar: @escaping @Sendable ([TranscriptSegment]) -> Void, progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
            var segments: [TranscriptSegment] = []
            for line in lines {
                segments.append(line)
                transcriptSoFar(segments)
            }
            return segments
        }
    }

    private struct RemoteClassifier: AdClassifier {
        let identifier = "remote"

        func adSpans(in transcript: [TranscriptSegment], context: AdClassificationContext) async throws -> [AdSpan] {
            []
        }

        func boundaryWordIndices(for requests: [AdBoundaryRequest]) async throws -> [Int?] {
            requests.map { _ in nil }
        }
    }

    private struct OnDeviceClassifier: AdClassifier {
        let identifier = "on-device"
        let runsOnDevice = true

        func adSpans(in transcript: [TranscriptSegment], context: AdClassificationContext) async throws -> [AdSpan] {
            []
        }

        func boundaryWordIndices(for requests: [AdBoundaryRequest]) async throws -> [Int?] {
            requests.map { _ in nil }
        }
    }
}
