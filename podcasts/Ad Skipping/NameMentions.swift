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
        !mentionRanges(in: segments.map(\.text)).isEmpty
    }

    /// Where the names are in each line, by line, as character offsets into that line, so they can be highlighted. A
    /// name split across two lines is marked in both.
    static func mentionRanges(in lines: [String]) -> [Int: [Range<Int>]] {
        let words = lines.enumerated().flatMap { line, text in
            Self.words(in: text).map { (line: line, range: $0.range, word: $0.word) }
        }
        let phrases = Set(phrases)

        var ranges: [Int: [Range<Int>]] = [:]
        for (first, second) in zip(words, words.dropFirst()) where phrases.contains("\(first.word) \(second.word)") {
            for word in [first, second] where ranges[word.line]?.last != word.range {
                ranges[word.line, default: []].append(word.range)
            }
        }
        return ranges
    }

    /// Each run of letters and digits, lowercased, with where it is in the text, split the same way as `normalized`
    private static func words(in text: String) -> [(word: String, range: Range<Int>)] {
        var words: [(String, Range<Int>)] = []
        var current = ""
        var start = 0
        for (offset, character) in text.enumerated() {
            if character.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains) {
                if current.isEmpty {
                    start = offset
                }
                current += character.lowercased()
            } else if !current.isEmpty {
                words.append((current, start..<offset))
                current = ""
            }
        }
        if !current.isEmpty {
            words.append((current, start..<text.count))
        }
        return words
    }

    /// Lowercased, with punctuation and runs of spaces between words turned into one space, so "Lucas, Parry." matches too
    static func normalized(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
