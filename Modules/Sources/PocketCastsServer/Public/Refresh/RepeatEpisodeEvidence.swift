import Foundation

/// The sentences of an episode's title and show notes that might say it's a repeat. Most episodes have none, and only these
/// sentences are shown to the model, so that it can't take an episode about something old for an old episode.
enum RepeatEpisodeEvidence {
    /// Broad on purpose, since the model decides what the sentences mean
    private static let wording = [
        #"re-?(air|run|broadcast|play|releas|publish|post|issu|visit|shar)(s|es|ed|ing|e|ting)?"#,
        #"encores?|repeats?(?! of)|throwback|flashback|rewind|picks|best of|favou?rites?"#,
        #"from (the|our) (archives?|vault)"#,
        #"(first|originally|previously) (\w+ )?(aired|published|released|broadcast|ran|recorded|appeared|posted|dropped)"#,
        #"(aired|published|released|broadcast|recorded) (originally|previously|first|earlier|last|back|in|on)"#,
        #"(on|taking) (a |our )?((\w+ )?break|holidays?|vacation)"#,
        #"another (listen|chance)|(listen|hear|play|share|sharing|bring|bringing) (\w+ ){0,3}again"#
    ].joined(separator: "|")

    /// Only at the start of a sentence, where it's about the episode and not about something the episode mentions
    private static let firstReleased = #"^\W*((this|the|today['’]s) (\w+ )?(episode|show|interview|conversation|story|podcast) )?(was |has )?(first|originally|previously) (aired|published|released|broadcast|ran|recorded|posted)\b"#

    /// Whether the title has a label like "(Encore)" or "[Classic]". Those need neither the show notes nor the model.
    static func isLabelledAsRepeat(title: String?) -> Bool {
        matches(#"[(\[]\s*(encore|classic|replay|repeat|re-?(run|broadcast|air|release|issue))( (episode|presentation))?\s*[)\]]"#, title ?? "")
    }

    static func sentences(title: String?, showNotes: String?) -> [String] {
        ([title ?? ""] + split(showNotes ?? "")).filter { matches(#"\b(\#(wording))\b"#, $0) }
    }

    /// The sentence, like "First published 14 July, 2026", that gives a full date from well before the release. Those need no model.
    /// Dates from the week before don't count, since some shows go out on the radio first.
    static func sentenceWithEarlierRelease(_ sentences: [String], released: Date?) -> String? {
        guard let released, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }

        return sentences.first { sentence in
            guard matches(firstReleased, sentence),
                  let match = detector.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)),
                  let date = match.date, let range = Range(match.range, in: sentence),
                  matches(#"\b(19|20)\d\d\b"#, String(sentence[range])) else { return false }
            return released.timeIntervalSince(date) > 7 * 24 * 60 * 60
        }
    }

    private static func split(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).flatMap { line in
            var sentences: [String] = []
            line.enumerateSubstrings(in: line.startIndex..., options: .bySentences) { sentence, _, _, _ in
                sentences.append((sentence ?? "").trimmingCharacters(in: .whitespaces))
            }
            return sentences
        }
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
