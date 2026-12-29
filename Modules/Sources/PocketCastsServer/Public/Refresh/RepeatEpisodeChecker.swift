import Foundation
import os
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

    /// An episode that can't be judged counts as new, so that new episodes are never lost. Only answers from the
    /// show notes are remembered in `RepeatEpisodeStore`.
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
            FileLog.shared.addMessage("RepeatEpisodeChecker: \(episodeUuid) \(title ?? "") is \(result), from: \(evidence.prefix(300))")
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
    /// The show notes of the podcast that was checked last. They come in one file for all of its episodes, so this saves
    /// downloading it again for each one.
    private static let latestShowNotes = OSAllocatedUnfairLock(initialState: (podcastUuid: "", episodes: [String: String]()))

    /// nil if the episode has none, throws if they can't be loaded
    private static func loadShowNotes(podcastUuid: String, episodeUuid: String) async throws -> String? {
        let latest = latestShowNotes.withLock { $0.podcastUuid == podcastUuid ? $0.episodes[episodeUuid] : nil }
        if let latest { return RepeatEpisodePrompt.plainText(fromHtml: latest) }

        let episodes = RepeatEpisodePrompt.showNotes(fromPodcastShowInfo: try await showInfoRetriever.loadShowInfoData(for: podcastUuid))
        latestShowNotes.withLock { $0 = (podcastUuid, episodes) }
        return episodes[episodeUuid].map(RepeatEpisodePrompt.plainText)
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
    static let version = 3

    /// Keeps the prompt within the on-device model's small context
    static let maxSentencesLength = 5000

    static let instructions = """
    You are given the TITLE of a podcast episode, the date it was RELEASED, and SENTENCES from its title and description. \
    Decide whether they say that the episode itself was released before and is being released again.

    Answer REPEAT if they call it a rerun, replay, rebroadcast, encore, re-release, republished episode, or a pick or \
    favorite from earlier, if it's a conversation that is being revisited, or if they say it first aired or was first \
    published well before RELEASED. For example:
    - "The show is back for a second season, so today we're revisiting our conversation about it."
    - "We're on a break, so here's one of our favorites from last year."

    Answer NEW for everything else, including:
    - A new look at something old, like "a reporter revisits an unsolved murder".
    - A film, series or concert that is itself a rerun, a remake, a re-release or an encore.
    - A list of favorites or picks that is new, like "our critics share their favorite films of the year".
    - A link to, a follow-up on, or clips from earlier episodes.
    - A first air date that is the same day as RELEASED or a few days before, since some shows go out on the radio first.

    Answer with only one word: REPEAT or NEW.
    """

    static func judge(title: String?, released: Date?, showNotes: String?, ask: (_ instructions: String, _ prompt: String) async throws -> String) async throws -> (result: RepeatCheckResult, evidence: String) {
        let sentences = RepeatEpisodeEvidence.sentences(title: title, showNotes: showNotes)
        let evidence = sentences.joined(separator: "\n")
        guard !sentences.isEmpty else { return (.isNew, "no replay wording") }
        if RepeatEpisodeEvidence.saysItWasReleasedEarlier(sentences, released: released) { return (.isRepeat, evidence) }

        let answer = try await ask(instructions, prompt(title: title, released: released, sentences: sentences))
        return (result(fromAnswer: answer), evidence)
    }

    static func prompt(title: String?, released: Date?, sentences: [String]) -> String {
        """
        TITLE: \(title ?? "")
        RELEASED: \(released.map(releaseDate) ?? "unknown")

        SENTENCES:
        \(sentences.map { "- \($0)" }.joined(separator: "\n").prefix(maxSentencesLength))
        """
    }

    /// Always in English, like the instructions, with the month as a word so it can't be mixed up with the day
    private static func releaseDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Locale(identifier: "en_US"), calendar: Calendar(identifier: .gregorian)))
    }

    static func result(fromAnswer answer: String) -> RepeatCheckResult {
        answer.trimmingCharacters(in: CharacterSet.letters.inverted).uppercased().hasPrefix("REPEAT") ? .isRepeat : .isNew
    }

    /// Each episode's show notes by its uuid, from the show notes endpoint's JSON for the whole podcast
    static func showNotes(fromPodcastShowInfo data: Data) -> [String: String] {
        let showInfo = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let episodes = (showInfo?["podcast"] as? [String: Any])?["episodes"] as? [[String: Any]] ?? []
        return episodes.reduce(into: [:]) { result, episode in
            guard let uuid = episode["uuid"] as? String else { return }
            result[uuid] = episode["show_notes"] as? String
        }
    }

    static func plainText(fromHtml html: String) -> String {
        html
            // Paragraphs often have no full stop, so they'd run into the next one
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "<(br|/p|/div|/li|/h[1-6])\\b[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "[^\\S\n]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " ?\n[ \n]*", with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
