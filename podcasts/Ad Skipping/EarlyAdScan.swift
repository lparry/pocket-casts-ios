import Foundation
import os

/// Many podcasts start with an ad, and transcribing a whole episode takes a while, so once the first three minutes are
/// transcribed their ads are found straight away. That result is provisional: it's zapped, but the episode still counts as
/// unscanned, and the full scan replaces it once the whole episode is transcribed.
enum EarlyAdScan {
    /// How much of the episode has to be transcribed before its ads are looked for early
    static let transcriptLength: TimeInterval = 180

    /// Whether the transcript so far is long enough. Shorter episodes never get there, and just have the usual scan.
    static func isDue(_ transcriptSoFar: [TranscriptSegment]) -> Bool {
        guard let last = transcriptSoFar.last else { return false }
        return last.end >= transcriptLength
    }

    /// Only an episode whose ads would be found as soon as it's transcribed is scanned early, so a podcast that's only
    /// transcribed, or a download that's waiting for Up Next, isn't paid for early either
    static func findsAdsOnceTranscribed(plan: AdSkippingManager.ScanPlan, findsAds: Bool) -> Bool {
        AdSkippingManager.nextStep(plan: plan, hasTranscript: true, findsAds: findsAds) == .findAds
    }

    /// The on-device model takes turns with transcribing, which is still going, so only classifiers that don't run on
    /// device are used. With none, there's no early scan.
    static func classifiers(from classifiers: [AdClassifier]) -> [AdClassifier] {
        classifiers.filter { !$0.runsOnDevice }
    }

    /// The end of the transcript so far isn't the end of the episode, but network branding and outro credits with no words
    /// after them are stretched on to the end of the episode, as if they were. So any that run past the transcript are
    /// dropped, rather than zapping the rest of the show. The full scan finds them where they really are.
    static func placed(_ spans: [AdSpan], transcribedUntil: TimeInterval) -> [AdSpan] {
        spans.filter { span in
            !((span.kind == .networkBranding || span.kind == .outroCredits) && span.end > transcribedUntil)
        }
    }

    /// An early result never replaces the full scan of the same download, which may have finished first
    static func canReplace(_ existing: EpisodeAdAnalysis?, audioFileSize: UInt64?) -> Bool {
        guard let existing else { return true }
        return existing.isProvisional || existing.audioFileSize != audioFileSize
    }

    /// When the full scan replaces an early one, ads the listener un-zapped stay un-zapped where the new ones overlap them
    static func carriedOverRestorations(_ restored: Set<AdSpan>, to spans: [AdSpan]) -> Set<AdSpan> {
        Set(spans.filter { span in
            restored.contains { $0.start < span.end && span.start < $0.end }
        })
    }
}

/// Watches the transcript grow during one transcription, and starts its early scan once, when it's long enough
final class EarlyAdScanTrigger: Sendable {
    private let hasFired = OSAllocatedUnfairLock(initialState: false)
    private let start: @Sendable ([TranscriptSegment]) -> Void

    init(start: @escaping @Sendable ([TranscriptSegment]) -> Void) {
        self.start = start
    }

    func transcriptGrew(_ transcriptSoFar: [TranscriptSegment]) {
        guard EarlyAdScan.isDue(transcriptSoFar) else { return }

        let isFirst = hasFired.withLock { hasFired in
            defer { hasFired = true }
            return !hasFired
        }
        if isFirst {
            start(transcriptSoFar)
        }
    }
}

extension EpisodeAdAnalysis {
    /// Found from the start of the transcript while the rest was still being transcribed. It's zapped, but doesn't count
    /// as scanned, so the full scan still runs and replaces it.
    var isProvisional: Bool {
        transcribedUntil != nil
    }

    /// Whether the episode is done with: scanned in full, rather than only early
    static func countsAsScanned(_ analysis: EpisodeAdAnalysis?) -> Bool {
        analysis.map { !$0.isProvisional } ?? false
    }
}
