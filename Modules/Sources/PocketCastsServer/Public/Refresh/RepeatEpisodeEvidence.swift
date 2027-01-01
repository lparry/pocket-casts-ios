import Foundation

/// Tells from fixed rules whether an episode is a repeat of an earlier one: its title or show notes say so, or there's an
/// earlier episode with much the same title and show notes.
enum RepeatEpisodeEvidence {
    private static let label = #"(encore|classic|replay|repeat|throwback|re-?(run|broadcast|air|release|issue))( (episode|presentation))?"#
    private static let released = #"(aired|published|released|broadcast(ed)?|ran|recorded|posted|dropped)"#
    private static let first = #"(first|originally|previously) (\w+ )?"#
    private static let episode = #"(episode|show|interview|conversation|story|podcast|piece|hour|segment|discussion)"#

    private static let titleRules = [
        // "The Paper Doll Club (Encore)", "Sports Gambling (Ep. 388 Rebroadcast)"
        #"[(\[]([^)\]]* )?\#(label)\s*[)\]]"#,
        // "Encore: My life", "Listen Again: It Takes Time"
        #"^(encore|replay|listen again|re-?(run|broadcast|air|release))( (episode|presentation))?\s*[:|–—-]"#,
        #"^encore of "#
    ].map(regex)

    /// Sentences that say when the episode was first released. They don't count when that was only days before, since some shows
    /// go out on the radio first.
    private static let firstReleaseRules = [
        // "This episode originally aired in 2021"
        #"^\W*(note: )?((a version of )?(this|the|today['’]s) (\w+ )?\#(episode) )(was |has |is )?\#(first)\#(released)\b"#,
        // "First broadcast in May, 2019". Without "this episode" there has to be a year, or it can be about anything.
        #"^\W*\#(first)\#(released)\b.*\b(19|20)\d\d\b"#,
        // "In this episode, originally aired in 2018, we…"
        #"(?<!since )\b(this|today['’]s) (\w+ )?\#(episode)\b,? (\w+ ){0,3}\#(first)\#(released)\b"#,
        #"\b(episode|piece|segment|interview) we \#(first)\#(released)\b"#,
        #"^\W*original (broadcast|air|release) date\b"#
    ].map(regex)

    private static let wordingRules = [
        #"^[(\[]\s*\#(label)\s*[)\]]"#,
        // "This is a repeat episode", "In today's encore episode"
        #"\b(an?|this|our|today['’]s|special) (\w+ )?(encore|re-?run|re-?broadcast|re-?release|re-?air|replay|repeat) (\w+ )?(\#(episode)|presentation|performance|edition)\b"#,
        #"\b(an?|this|our) encore of (one of )?(our|an?|the)\b"#,
        #"\b(we['’](re|ll)|we are|we|i['’]m) (\w+ ){0,2}(re-?air(ing)?|re-?run(ning)?|re-?broadcast(ing)?|replay(ing)?|re-?releas(e|ing)|re-?publish(ing)?|re-?post(ing)?|re-?shar(e|ing))\b"#,
        // Shows also revisit places and cases, so it has to be an episode or a conversation
        #"^(?!plus\b|later\b|starting\b|next\b).*\b(we['’](re|ll)|we are|we|i['’]m) (\w+ ){0,2}re-?visit(ing)? (\S+ ){0,7}?(episodes?|conversations?|interviews?|segments?|discussions?|favou?rites?|(our|(19|20)\d\d) (\S+ )?stor(y|ies))\b"#,
        #"\b(here['’]s|this week|today|bring(ing)? you|sharing) (\S+ ){0,8}?(episodes?|conversations?|interviews?|favou?rites?) from (the|our) (archives?|vault)\b"#,
        #"\b(bring(ing)? you|here['’]s|with) (\w+ of )?(an?|our) ((19|20)\d\d )?favou?rite ((19|20)\d\d )?(episode|conversation|interview|stor(y|ies))s?\b"#
    ].map(regex)

    private static let week: TimeInterval = 7 * 24 * 60 * 60

    /// Why the episode is a repeat, or nil if it isn't
    static func reason(episode: EpisodeShowNotes, in podcast: PodcastShowNotes) -> RepeatReason? {
        if matches(titleRules, episode.title) { return RepeatReason(sentences: [episode.title]) }

        if let sentence = sentences(episode.text).first(where: { says($0, released: episode.released) }) {
            return RepeatReason(sentences: [sentence])
        }

        return earlierRelease(of: episode, in: podcast).map { RepeatReason(sentences: [], earlierRelease: $0) }
    }

    private static func earlierRelease(of episode: EpisodeShowNotes, in podcast: PodcastShowNotes) -> Date? {
        guard let released = episode.released else { return nil }

        return podcast.episodes.values.filter { other in
            guard let otherReleased = other.released, released.timeIntervalSince(otherReleased) > week else { return false }
            return podcast.isSame(episode, other)
        }.compactMap(\.released).min()
    }

    private static func says(_ sentence: String, released: Date?) -> Bool {
        if matches(wordingRules, sentence) { return true }
        guard matches(firstReleaseRules, sentence) else { return false }

        guard let released, let dates = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return true }
        return !dates.matches(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)).contains { match in
            match.date.map { abs(released.timeIntervalSince($0)) <= week } ?? false
        }
    }

    // MARK: - Text

    private static func sentences(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).flatMap { line in
            var sentences: [String] = []
            line.enumerateSubstrings(in: line.startIndex..., options: .bySentences) { sentence, _, _, _ in
                sentences.append((sentence ?? "").trimmingCharacters(in: .whitespaces))
            }
            return sentences
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static func matches(_ rules: [NSRegularExpression], _ text: String) -> Bool {
        rules.contains { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
    }
}
