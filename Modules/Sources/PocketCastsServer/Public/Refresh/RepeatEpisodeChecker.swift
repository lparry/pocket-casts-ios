import Foundation
import PocketCastsDataModel
import PocketCastsUtils
#if os(iOS)
import FoundationModels
#endif

public enum RepeatCheckResult: Sendable {
    case isRepeat
    case isNew
    /// The check can't be done now, but it can be later
    case tryLater
}

protocol RepeatEpisodeChecking: Sendable {
    func check(podcastUuid: String, episodeUuid: String, title: String?, released: Date?) async -> RepeatCheckResult
}

/// Uses Apple's on-device model to tell from an episode's title and show notes whether it's a repeat of an earlier episode
public struct RepeatEpisodeChecker: RepeatEpisodeChecking {
    private static let showInfoRetriever = ShowInfoDataRetriever()

    public init() {}

    /// Whether this device has the on-device model, with Apple Intelligence turned on
    public static var isAvailable: Bool {
        #if os(iOS)
        if #available(iOS 26, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    /// An episode that can't be judged counts as new, so that new episodes are never lost. Only the model's own answers are
    /// remembered in `RepeatEpisodeStore`.
    public func check(podcastUuid: String, episodeUuid: String, title: String?, released: Date?) async -> RepeatCheckResult {
        #if os(iOS)
        if let isRepeat = RepeatEpisodeStore.shared.isRepeat(episodeUuid: episodeUuid) {
            return isRepeat ? .isRepeat : .isNew
        }

        guard #available(iOS 26, *), Self.isAvailable else {
            FileLog.shared.addMessage("RepeatEpisodeChecker: the on-device model isn't available, treating \(episodeUuid) as new")
            return .isNew
        }

        let showNotes: String?
        do {
            showNotes = try await Self.loadShowNotes(podcastUuid: podcastUuid, episodeUuid: episodeUuid)
        } catch {
            FileLog.shared.addMessage("RepeatEpisodeChecker: couldn't load the show notes of \(episodeUuid), trying again later: \(error)")
            return .tryLater
        }

        do {
            let (result, evidence) = try await RepeatEpisodePrompt.judge(title: title, released: released, showNotes: showNotes, ask: Self.askModel)
            FileLog.shared.addMessage("RepeatEpisodeChecker: \(episodeUuid) \(title ?? "") is \(result), the model quoted: \(evidence.prefix(200))")
            // Without show notes the answer is only a guess from the title, so it's made again once they're there
            if showNotes != nil {
                RepeatEpisodeStore.shared.save(isRepeat: result == .isRepeat, episodeUuid: episodeUuid)
            }
            return result
        } catch {
            // Requests are limited while the app is in the background
            let isRateLimited = Self.isRateLimited(error)
            FileLog.shared.addMessage("RepeatEpisodeChecker: couldn't check \(episodeUuid), \(isRateLimited ? "trying again later" : "treating it as new"): \(error)")
            return isRateLimited ? .tryLater : .isNew
        }
        #else
        return .isNew
        #endif
    }

    #if os(iOS)
    /// Uses the podcast's show notes from an earlier load if the episode is in them. nil if it has none, throws if they can't be loaded.
    private static func loadShowNotes(podcastUuid: String, episodeUuid: String) async throws -> String? {
        if let cached = try await showInfoRetriever.loadEpisodeDataFromCache(for: podcastUuid, episodeUuid: episodeUuid, useCacheOnly: true) {
            return RepeatEpisodePrompt.showNotes(fromShowInfo: cached)
        }

        let podcastShowInfo = try await showInfoRetriever.loadShowInfoData(for: podcastUuid)
        return RepeatEpisodePrompt.showNotes(fromPodcastShowInfo: podcastShowInfo, episodeUuid: episodeUuid)
    }

    /// The permissive guardrails keep episodes about crime or violent news from being refused. They only apply to plain text,
    /// so the answers are text instead of generated types.
    @available(iOS 26, *)
    @Sendable static func askModel(instructions: String, prompt: String) async throws -> String {
        let session = LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations), instructions: instructions)
        return try await session.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy)).content
    }

    @available(iOS 26, *)
    private static func isRateLimited(_ error: Error) -> Bool {
        if #available(iOS 27, *), case .rateLimited = error as? LanguageModelError {
            return true
        }
        if case .rateLimited = error as? LanguageModelSession.GenerationError {
            return true
        }
        return false
    }
    #endif
}

enum RepeatEpisodePrompt {
    /// Raise this when the prompt changes, so that episodes are checked again with the new one
    static let version = 2

    /// Keeps the prompt within the on-device model's small context. Most show notes are much shorter.
    static let maxShowNotesLength = 5000

    /// The first question. Asking for the words themselves, instead of a verdict, keeps the model from taking an episode about
    /// something old for an old episode.
    static let evidenceInstructions = """
    You look for the words that say a podcast episode was released before and is being released again.

    Copy those words exactly from the TITLE or the SHOW NOTES, at most one sentence. They often look like:
    - "This episode originally aired on March 14th, 2023."
    - "First published 14 July, 2026"
    - "The show is back for a second season, so today we're revisiting our conversation about it."
    - "We're on a break, so here's one of our favorites from last year."
    - "Replay:", "Encore:" or "Best of 2026:" at the start of a title

    The words have to be about this podcast episode. Dates and events in the story it tells don't count.

    If there are no such words, which is true for most episodes, answer NONE. Answer with only the copied words or NONE.
    """

    /// The second question, about nothing but the words from the first
    static let verdictInstructions = """
    You are given WORDS from the title or description of a podcast episode, and the date the episode was RELEASED. \
    Decide whether the WORDS say that the episode itself was released before and is being released again.

    Answer REPEAT if they call it a rerun, replay, rebroadcast, encore, re-release, republished episode, a pick or \
    favorite from earlier, or a conversation that is being revisited, or if they say it first aired or was first \
    published well before RELEASED.

    Answer NEW for everything else, including:
    - An old event, like "the 2018 scandal" or "eight years after it happened".
    - A new look at something old, like "a reporter revisits an unsolved murder".
    - A film, series or concert that is itself a rerun, a remake, a re-release or an encore.
    - A link to, a follow-up on, or clips from earlier episodes.
    - A first air date that is the same day as RELEASED or a few days before, since some shows go out on the radio first.

    Answer with only one word: REPEAT or NEW.
    """

    /// Only a repeat if the model finds words that say so, they really are in the title or show notes, and they still say so by themselves
    static func judge(title: String?, released: Date?, showNotes: String?, ask: (_ instructions: String, _ prompt: String) async throws -> String) async throws -> (result: RepeatCheckResult, evidence: String) {
        let evidence = try await ask(evidenceInstructions, prompt(title: title, released: released, showNotes: showNotes))
        guard isQuote(evidence, title: title, showNotes: showNotes) else { return (.isNew, evidence) }

        let verdict = try await ask(verdictInstructions, """
        RELEASED: \(released.map(releaseDate) ?? "unknown")
        WORDS: \(evidence)
        """)
        return (result(fromAnswer: verdict), evidence)
    }

    /// Ignores punctuation, spacing and case, which the model doesn't always copy exactly
    static func isQuote(_ evidence: String, title: String?, showNotes: String?) -> Bool {
        let words = words(in: evidence)
        guard !words.isEmpty, words != ["none"] else { return false }

        return [title, showNotes].contains { text in
            " \(Self.words(in: text ?? "").joined(separator: " ")) ".contains(" \(words.joined(separator: " ")) ")
        }
    }

    private static func words(in text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    static func prompt(title: String?, released: Date?, showNotes: String?) -> String {
        """
        TITLE: \(title ?? "")
        RELEASED: \(released.map(releaseDate) ?? "unknown")

        SHOW NOTES:
        \(shortened(showNotes ?? ""))
        """
    }

    /// Always in English, like the instructions, with the month as a word so it can't be mixed up with the day
    private static func releaseDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Locale(identifier: "en_US"), calendar: Calendar(identifier: .gregorian)))
    }

    static func result(fromAnswer answer: String) -> RepeatCheckResult {
        answer.trimmingCharacters(in: CharacterSet.letters.inverted).uppercased().hasPrefix("REPEAT") ? .isRepeat : .isNew
    }

    /// The show notes as plain text, from an episode's JSON in the show notes endpoint
    static func showNotes(fromShowInfo showInfo: String?) -> String? {
        guard let data = showInfo?.data(using: .utf8),
              let episode = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let html = episode["show_notes"] as? String else { return nil }

        return plainText(fromHtml: html)
    }

    /// The show notes of one episode as plain text, from the show notes endpoint's JSON for the whole podcast
    static func showNotes(fromPodcastShowInfo data: Data, episodeUuid: String) -> String? {
        let showInfo = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let episodes = (showInfo?["podcast"] as? [String: Any])?["episodes"] as? [[String: Any]]
        let episode = episodes?.first { $0["uuid"] as? String == episodeUuid }
        return (episode?["show_notes"] as? String).map(plainText)
    }

    private static func plainText(fromHtml html: String) -> String {
        html
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Long show notes lose their middle, since the start and the end are where a repeat is mentioned
    private static func shortened(_ showNotes: String) -> String {
        guard showNotes.count > maxShowNotesLength else { return showNotes }
        return "\(showNotes.prefix(maxShowNotesLength * 3 / 4)) … \(showNotes.suffix(maxShowNotesLength / 4))"
    }
}
