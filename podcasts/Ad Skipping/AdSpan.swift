import Foundation

/// A stretch of an episode that's an ad, in the listener's own playback timeline.
///
/// Times come from transcribing the downloaded file, so dynamically inserted ads land
/// wherever they are in this particular download.
struct AdSpan: Codable, Equatable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        /// A sponsor read by the host
        case hostRead = "host_read"
        /// A produced or dynamically inserted ad
        case inserted
        /// A promo for another show
        case crossPromo = "cross_promo"
        /// The show asking for support, reviews, Patreon or merch
        case selfPromo = "self_promo"
        /// A brief publisher or network ident, like "Pushkin." and a sting, before the show starts or after it ends
        case networkBranding = "network_branding"
        /// The closing credits at the end of the show, listing who made it, with any plug or request to subscribe
        case outroCredits = "outro_credits"
    }

    let start: TimeInterval
    let end: TimeInterval
    let kind: Kind
    /// The advertised brand or show, when the classifier could tell
    let sponsor: String?

    var duration: TimeInterval {
        end - start
    }

    /// Anything shorter is almost certainly the hosts talking, not an ad. Real inserted ads on the listener's
    /// phone were as short as 14.3s, and a broadcaster's own promos as short as 5.2s. Network branding can be a single
    /// word and a sting, so it's only kept at the very start or end of an episode instead (see `EpisodeEdges`).
    var minimumDuration: TimeInterval {
        switch kind {
        case .hostRead, .inserted:
            12
        case .crossPromo:
            8
        case .selfPromo, .outroCredits:
            5
        case .networkBranding:
            1
        }
    }

    /// Anything longer isn't just an ident, so it's likely the show's own intro or outro
    var maximumDuration: TimeInterval? {
        kind == .networkBranding ? 15 : nil
    }

    func contains(_ time: TimeInterval) -> Bool {
        time >= start && time < end
    }
}

/// One or more ads in a row, skipped together
struct AdSkip: Equatable {
    let spans: [AdSpan]

    var start: TimeInterval {
        spans.first?.start ?? 0
    }

    var end: TimeInterval {
        spans.last?.end ?? 0
    }
}

/// What was said in an ad, and just before and after it, to check it was found in the right place
struct AdTranscriptExcerpt: Equatable {
    let before: String
    let ad: String
    let after: String
}

/// One word of an on-device transcript, with when it was spoken
struct TimedWord: Codable, Equatable {
    let start: TimeInterval
    let end: TimeInterval
    let text: String
}

/// One timestamped line of an on-device transcript
struct TranscriptSegment: Codable, Equatable {
    let start: TimeInterval
    let end: TimeInterval
    let text: String
    /// The words in the line, used to find exactly where an ad starts and ends
    var words: [TimedWord] = []
}

extension TranscriptSegment {
    /// Groups words into short lines, breaking at the end of a sentence, at a pause, or before a line gets too long.
    /// Short lines let the classifier place an ad's edges close to where they really are.
    static func lines(from words: [TimedWord], maxDuration: TimeInterval = 5, pause: TimeInterval = 0.5) -> [TranscriptSegment] {
        var lines: [TranscriptSegment] = []
        var current: [TimedWord] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            lines.append(TranscriptSegment(start: first.start, end: last.end, text: current.map(\.text).joined(separator: " "), words: current))
            current = []
        }

        for word in words {
            if let first = current.first, let previous = current.last,
               word.start - previous.end >= pause || word.end - first.start > maxDuration {
                flush()
            }

            current.append(word)

            if let lastCharacter = word.text.last, ".?!".contains(lastCharacter) {
                flush()
            }
        }
        flush()

        return lines
    }
}

/// The ads found in one downloaded episode, persisted so each download is only analysed once
struct EpisodeAdAnalysis: Codable, Equatable {
    /// Bump to rescan every episode when the way ads are found improves
    static let currentVersion = 5
    /// Analyses from this version on are still skipped while they wait to be scanned again. Version 3 is from before network
    /// branding was looked for, and version 4 from before outro credits were.
    static let oldestUsableVersion = 3

    let version: Int
    let episodeUuid: String
    let analyzedAt: Date
    /// Which `AdClassifier` produced the spans
    let classifier: String
    /// The size of the download that was transcribed, so a re-download with different ads isn't skipped with stale spans
    let audioFileSize: UInt64?
    let transcriptSegmentCount: Int
    let spans: [AdSpan]
    /// Set when the spans look implausible, so they're shown but never skipped
    var isSuspect = false
    /// How long each step of the scan took
    var timings: AdScanTimings?
    /// The gaps between neighbouring ads with nothing said in them, which are skipped along with the ads either side.
    /// Nil in scans from before they were looked for.
    var wordlessGaps: [WordlessGap]?
    /// For an early scan, made while the episode was still being transcribed, how far the transcript had got. Nil for a
    /// full scan. See `EarlyAdScan`.
    var transcribedUntil: TimeInterval?
}

/// A stretch between two neighbouring ads with no words in it, like a sting, music or ambience. It's skipped along with
/// the ads, but only when both of them are being skipped.
struct WordlessGap: Codable, Equatable, Hashable {
    let start: TimeInterval
    let end: TimeInterval

    /// The gaps between neighbouring ads in which nothing is said at all. A line without word timings counts as said
    /// throughout, so a gap is only wordless when the transcript is sure of it.
    static func between(_ spans: [AdSpan], transcript: [TranscriptSegment]) -> [WordlessGap] {
        let words = transcript.flatMap { segment in
            segment.words.isEmpty ? [TimedWord(start: segment.start, end: segment.end, text: segment.text)] : segment.words
        }
        let sorted = spans.sorted { $0.start < $1.start }
        return zip(sorted, sorted.dropFirst()).compactMap { previous, next in
            guard next.start > previous.end else { return nil }
            let saysSomething = words.contains { $0.end > previous.end && $0.start < next.start }
            return saysSomething ? nil : WordlessGap(start: previous.end, end: next.start)
        }
    }
}

/// How long each step of a scan took, to see where the time goes
struct AdScanTimings: Codable, Equatable {
    /// How much audio there was
    var audioDuration: TimeInterval?
    /// Nil when a saved transcript was reused
    var transcription: TimeInterval?
    var firstPass: TimeInterval = 0
    var edgePass: TimeInterval = 0
    var audioSnapping: TimeInterval = 0
    /// How many ad edges moved onto a silence or change in loudness, out of `edgeCount`. Nil in scans from before it was kept.
    var snappedEdges: Int?
    var edgeCount: Int?
    /// Set when the audio couldn't be read, so no edges were moved
    var audioUnreadable: Bool?

    /// How many seconds of audio were transcribed each second
    var transcriptionSpeed: Double? {
        guard let audioDuration, let transcription, transcription > 0 else { return nil }
        return audioDuration / transcription
    }
    var logDescription: String {
        let transcribed = if let transcription {
            String(format: "transcribed %.0fs of audio in %.1fs (%.1fx)", audioDuration ?? 0, transcription, transcriptionSpeed ?? 0)
        } else {
            "reused the saved transcript"
        }
        let snapping = if audioUnreadable == true {
            " (couldn't read the audio)"
        } else if let snappedEdges, let edgeCount {
            " (moved \(snappedEdges) of \(edgeCount) edges)"
        } else {
            ""
        }
        return transcribed + String(format: ", first pass %.1fs, edge pass %.1fs, audio snapping %.1fs", firstPass, edgePass, audioSnapping) + snapping
    }
}

extension EpisodeAdAnalysis {
    /// Found before the latest improvements, so it's still used but scanned again when the scanning limits allow
    var isDueRescan: Bool {
        version < Self.currentVersion
    }

    /// Whether this many ads couldn't be right: more than 40% of the episode, or more than 24 ad breaks an hour.
    /// Breaks are counted rather than ads, since several back-to-back ads in one break are common, joined the same way
    /// playback skips them. A real news episode on the listener's phone had 8 ads, 23% of its length, at about 19 an hour.
    static func looksWrong(_ spans: [AdSpan], duration: TimeInterval) -> Bool {
        guard duration > 0 else { return false }

        let adTime = spans.reduce(0) { $0 + $1.duration }
        let breaks = breakCount(spans)
        let perHour = Double(breaks) / (duration / 3600)
        return adTime / duration > 0.4 || (breaks > 6 && perHour > 24)
    }

    /// Network branding and outro credits are extra moments at the start or end, so they aren't counted as breaks
    static func breakCount(_ spans: [AdSpan]) -> Int {
        let sorted = spans.filter { $0.kind != .networkBranding && $0.kind != .outroCredits }.sorted { $0.start < $1.start }
        return zip(sorted, sorted.dropFirst()).reduce(sorted.isEmpty ? 0 : 1) { count, pair in
            AdSkippingManager.isSameBreak(pair.0, pair.1) ? count : count + 1
        }
    }

    /// Analyses from before ad breaks were counted could be marked suspect for having lots of ads in a few breaks,
    /// so a suspect one is judged again rather than rescanned. `duration` is the episode's, when it's known.
    func rejudged(duration: TimeInterval) -> EpisodeAdAnalysis {
        guard isSuspect else { return self }

        let duration = duration > 0 ? duration : timings?.audioDuration ?? 0
        guard duration > 0, !Self.looksWrong(spans, duration: duration) else { return self }

        var analysis = self
        analysis.isSuspect = false
        return analysis
    }
}

enum AdSkippingError: LocalizedError {
    case notDownloaded
    case noClassifier
    case transcriptionUnavailable
    case unsupportedLocale(Locale)
    case emptyTranscript
    case classifierFailed(String)
    /// The classifier couldn't be reached or turned the request away, so it's worth trying again later
    case classifierUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .notDownloaded:
            "The episode isn't downloaded"
        case .noClassifier:
            "Add an OpenRouter key to find ads"
        case .transcriptionUnavailable:
            "On-device transcription needs iOS 26 or later on a supported device"
        case .unsupportedLocale(let locale):
            "On-device transcription doesn't support \(locale.identifier)"
        case .emptyTranscript:
            "The transcript came back empty"
        case .classifierFailed(let message), .classifierUnavailable(let message):
            message
        }
    }

    /// Whether the error is a network or account problem that will likely clear up, rather than something about the episode
    static func isRetryable(_ error: Error) -> Bool {
        if error is URLError {
            return true
        }
        if case AdSkippingError.classifierUnavailable = error {
            return true
        }
        return false
    }

    /// Whether scanning the same file with the same classifiers would only fail the same way again, so it's not worth
    /// repeating until one of them changes. Unexpected errors, like the speech model failing to download, aren't counted.
    static func isPermanent(_ error: Error) -> Bool {
        guard let error = error as? AdSkippingError else { return false }

        switch error {
        case .classifierFailed, .emptyTranscript, .unsupportedLocale, .transcriptionUnavailable:
            return true
        case .notDownloaded, .noClassifier, .classifierUnavailable:
            return false
        }
    }
}
