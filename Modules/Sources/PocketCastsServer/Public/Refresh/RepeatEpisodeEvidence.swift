import Foundation

/// An episode in the show notes file of its podcast
struct EpisodeShowNotes {
    let title: String
    let released: Date?
    let text: String
}

/// Tells from fixed rules whether an episode is a repeat of an earlier one: its title or show notes say so, or the podcast has
/// an earlier episode with the same title and much the same show notes. Apple's on-device model was worse at this, it took any
/// mention of an encore or an earlier release for a repeat.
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

    /// Parts of a title that are different when an episode is repeated, like "(Update)", "(2021)" or "(Ep. 511 Replay)"
    private static let changingTitleParts = regex(#"[(\[]([^)\]]*\b(update|updated|\#(label))|(19|20)\d\d)\s*[)\]]"#)

    /// How much of the show notes has to be the same for an earlier episode with the same title to count
    private static let minSimilarity = 0.5

    private static let week: TimeInterval = 7 * 24 * 60 * 60

    /// Why the episode is a repeat, or nil if it isn't
    static func reason(episode: EpisodeShowNotes, others: some Sequence<EpisodeShowNotes>) -> RepeatReason? {
        if matches(titleRules, episode.title) { return RepeatReason(sentences: [episode.title]) }

        if let sentence = sentences(episode.text).first(where: { says($0, released: episode.released) }) {
            return RepeatReason(sentences: [sentence])
        }

        return earlierRelease(of: episode, in: others).map { RepeatReason(sentences: [], earlierRelease: $0) }
    }

    private static func says(_ sentence: String, released: Date?) -> Bool {
        if matches(wordingRules, sentence) { return true }
        guard matches(firstReleaseRules, sentence) else { return false }

        guard let released, let dates = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return true }
        return !dates.matches(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)).contains { match in
            match.date.map { abs(released.timeIntervalSince($0)) <= week } ?? false
        }
    }

    // MARK: - Same title

    private static func earlierRelease(of episode: EpisodeShowNotes, in others: some Sequence<EpisodeShowNotes>) -> Date? {
        guard let released = episode.released else { return nil }

        // A repeat can have something before its title, like "Selects: How Pollen Works"
        let titles = Set([episode.title] + [":", "|"].compactMap { separator in
            episode.title.range(of: separator).map { String(episode.title[$0.upperBound...]) }
        }).map(comparableTitle).filter { !$0.isEmpty }
        let words = words(episode.text)

        return others.compactMap { other -> Date? in
            guard let date = other.released, released.timeIntervalSince(date) > week, titles.contains(comparableTitle(other.title)) else { return nil }

            let otherWords = self.words(other.text)
            let fewest = min(words.count, otherWords.count)
            return fewest > 0 && Double(words.intersection(otherWords).count) / Double(fewest) >= minSimilarity ? date : nil
        }.min()
    }

    private static func comparableTitle(_ title: String) -> String {
        changingTitleParts.stringByReplacingMatches(in: title, range: NSRange(title.startIndex..., in: title), withTemplate: " ")
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The longer words, which say what the episode is about
    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 3 })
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
