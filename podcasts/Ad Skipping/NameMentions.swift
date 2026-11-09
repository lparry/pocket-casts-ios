import Foundation
import os

/// Finds whether an episode's on-device transcript, the one Ad Zapping saves, mentions Lucas Parry or Evel Knievel,
/// including as they're likely to be misspelled
final class NameMentions {
    static let shared = NameMentions()

    /// Each name as first names and surnames, with the ways a transcription is likely to misspell them
    static let names: [(firstNames: [String], surnames: [String])] = [
        (["lucas", "lukas", "lucus", "lukus"],
         ["parry", "perry", "pary", "pery", "parrie", "parri", "perrie"]),
        (["evel", "evil", "evol", "eval", "evell", "evelle"],
         ["knievel", "kanevel", "kenevil", "kenevel", "kenivel", "kenievel", "knievil", "kneevel", "knevel", "knieval", "kinevil", "kinevel", "canevel", "conevel"])
    ]

    /// Every first name with every surname of the same name, lowercase with one space between, as `normalized` leaves the transcript
    static let phrases: [String] = names.flatMap { name in
        name.firstNames.flatMap { first in name.surnames.map { "\(first) \($0)" } }
    }

    private let transcriptStore: TranscriptStore
    /// Whether each transcript mentions a phrase, by episode and the size of the file it was made from
    private let found = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])

    init(transcriptStore: TranscriptStore = TranscriptStore()) {
        self.transcriptStore = transcriptStore
    }

    /// Nil when there's no transcript of this file yet. Reads the transcript the first time, so call it off the main thread.
    func mentions(episodeUuid: String, audioFileSize: UInt64?) -> Bool? {
        let key = "\(episodeUuid).\(audioFileSize.map(String.init) ?? "unknown")"
        if let cached = found.withLock({ $0[key] }) { return cached }

        guard let transcript = transcriptStore.transcript(for: episodeUuid, audioFileSize: audioFileSize) else { return nil }
        let mentions = Self.mentions(in: transcript.segments)
        found.withLock { $0[key] = mentions }
        return mentions
    }

    /// Searches the lines joined together, so a name split across two lines is still found. Only whole words match, so
    /// "Lucas Parrish" isn't taken for "Lucas Parri".
    static func mentions(in segments: [TranscriptSegment]) -> Bool {
        let text = " \(normalized(segments.map(\.text).joined(separator: " "))) "
        return phrases.contains { text.contains(" \($0) ") }
    }

    /// Lowercased, with punctuation and runs of spaces between words turned into one space, so "Lucas, Parry." matches too
    static func normalized(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
