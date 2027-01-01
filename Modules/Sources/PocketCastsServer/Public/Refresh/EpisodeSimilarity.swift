import Foundation

/// An episode in the show notes file of its podcast
struct EpisodeShowNotes {
    let title: String
    let released: Date?
    let text: String

    let titleWords: Set<String>
    /// Without the short ones, which say little about the episode
    let textWords: Set<String>

    init(title: String, released: Date?, text: String) {
        self.title = title
        self.released = released
        self.text = text
        titleWords = Set(Self.words(title))
        textWords = Set(Self.words(text).filter { $0.count > 3 })
    }

    /// The numbers in the title, like those of an episode or a part, but not years
    var titleNumbers: Set<Int> {
        Set(title.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { (1 ... 3).contains($0.count) }.compactMap { Int($0) })
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
}

/// The show notes of a podcast's episodes by their uuids. It counts how many episodes have each word, since a word that few have
/// says much more about which episode it is than the podcast's name or the text that's below every episode.
struct PodcastShowNotes {
    let episodes: [String: EpisodeShowNotes]
    private let titleCounts: [String: Int]
    private let textCounts: [String: Int]

    init(episodes: [String: EpisodeShowNotes] = [:]) {
        self.episodes = episodes
        titleCounts = Self.counts(episodes.values.map(\.titleWords))
        textCounts = Self.counts(episodes.values.map(\.textWords))
    }

    /// How alike two episodes need to be to count as the same one
    private static let minSimilarity = 0.58

    /// How alike the show notes of episodes from two podcasts need to be. Podcasts that share an episode mostly share its show notes,
    /// while two that made their own episodes about a subject can give them the same title.
    private static let minTextSimilarityAcrossPodcasts = 0.3

    /// How many words that no other episode has they need to share, or more words that some others do have
    private static let minSharedWords = 2.0

    /// Whether two episodes are the same one, going by how many of their distinctive words they share. The titles and the show notes
    /// count equally, so that show notes that are almost the same make up for a title that was changed, and the other way around.
    /// - Parameter other: The podcast of the second episode, if it's another one
    func isSame(_ first: EpisodeShowNotes, _ second: EpisodeShowNotes, from other: PodcastShowNotes? = nil) -> Bool {
        // The parts of a series have much the same titles and show notes
        let (numbers, otherNumbers) = (first.titleNumbers, second.titleNumbers)
        guard numbers.isSubset(of: otherNumbers) || otherNumbers.isSubset(of: numbers) else { return false }

        let count = Double(episodes.count + (other?.episodes.count ?? 0) + 1)
        let titles = Self.similarity(first.titleWords, second.titleWords) { word in
            log(count / Double(max(1, (titleCounts[word] ?? 0) + (other?.titleCounts[word] ?? 0))))
        }
        // The show notes can't make up for more than this
        guard (titles.similarity + 1) / 2 >= Self.minSimilarity else { return false }

        let texts = Self.similarity(first.textWords, second.textWords) { word in
            log(count / Double(max(1, (textCounts[word] ?? 0) + (other?.textCounts[word] ?? 0))))
        }
        guard other == nil || texts.similarity >= Self.minTextSimilarityAcrossPodcasts else { return false }

        // A daily bulletin can have the same title and show notes every day, with no word that only a few episodes have
        return (titles.similarity + texts.similarity) / 2 >= Self.minSimilarity && titles.shared + texts.shared >= Self.minSharedWords * log(count)
    }

    /// The title's most distinctive words, with the most distinctive one first
    func distinctiveTitleWords(of episode: EpisodeShowNotes) -> [String] {
        episode.titleWords.filter { $0.count > 3 }.sorted { (titleCounts[$0] ?? 0, -$0.count, $0) < (titleCounts[$1] ?? 0, -$1.count, $1) }
    }

    /// From 0 to 1. This is halfway between the part of all the words that's shared and the part of the shorter text that's shared,
    /// since a repeat often has a shorter or longer version of the same text.
    private static func similarity(_ first: Set<String>, _ second: Set<String>, weight: (String) -> Double) -> (similarity: Double, shared: Double) {
        func total(_ words: Set<String>) -> Double { words.reduce(0) { $0 + weight($1) } }
        let (firstTotal, secondTotal, shared) = (total(first), total(second), total(first.intersection(second)))
        guard shared > 0 else { return (0, 0) }

        return ((shared / (firstTotal + secondTotal - shared) + shared / min(firstTotal, secondTotal)) / 2, shared)
    }

    private static func counts(_ words: [Set<String>]) -> [String: Int] {
        words.reduce(into: [:]) { counts, words in
            for word in words {
                counts[word, default: 0] += 1
            }
        }
    }
}
