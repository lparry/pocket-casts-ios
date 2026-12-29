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
            let answer = try await Self.modelAnswer(title: title, released: released, showNotes: showNotes)
            let result = RepeatEpisodePrompt.result(fromAnswer: answer)
            FileLog.shared.addMessage("RepeatEpisodeChecker: \(episodeUuid) \(title ?? "") is \(result), the model answered \(answer.prefix(40))")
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
    /// so the answer is a word instead of a generated type.
    @available(iOS 26, *)
    static func modelAnswer(title: String?, released: Date?, showNotes: String?) async throws -> String {
        let session = LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations), instructions: RepeatEpisodePrompt.instructions)
        let prompt = RepeatEpisodePrompt.prompt(title: title, released: released, showNotes: showNotes)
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
    static let version = 1

    /// Keeps the prompt within the on-device model's small context. Most show notes are much shorter.
    static let maxShowNotesLength = 5000

    static let instructions = """
    You decide whether a podcast episode is a repeat, from its title, release date and show notes.

    Answer REPEAT if the episode itself was released before and is being released again: a rerun, replay, rebroadcast, \
    encore, re-release, republished episode, or one from the archive. Show notes often say so in passing, like:
    - "This episode originally aired on March 14th, 2023."
    - "The show is back for a second season, so today we're revisiting our conversation about it."
    - "We're on a break, so here's one of our favorites from last year."

    If the show notes say when the episode first aired or was first published, compare that with RELEASED. Well before \
    RELEASED means REPEAT. The same day, or a few days before, means NEW, since some shows go out on the radio first.

    Answer NEW for everything else, including:
    - A new episode about something old, like "a reporter revisits an unsolved murder".
    - A new episode about a film, series or concert that is itself a rerun, a remake, a re-release or an encore.
    - A new episode that follows up on earlier ones, or plays clips from them.
    - Show notes that only link to or recommend earlier episodes.
    - Show notes that don't say either way.

    Answer with only one word: REPEAT or NEW.
    """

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
