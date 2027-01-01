import Foundation
import os
import PocketCastsDataModel
import PocketCastsUtils

public enum RepeatCheckResult: Sendable {
    case isRepeat
    case isNew
    /// The check can't be done now, but it can be later
    case tryLater
}

protocol RepeatEpisodeChecking: Sendable {
    func check(podcastUuid: String, episodeUuid: String, title: String?, released: Date?) async -> RepeatCheckResult
}

/// Tells from the show notes of an episode and of other episodes whether it's a repeat of an earlier episode. Fixed
/// rules find the clear ones, and `RepeatEpisodeModels` judges the rest.
public struct RepeatEpisodeChecker: RepeatEpisodeChecking {
    private static let showInfoRetriever = ShowInfoDataRetriever()

    /// The show notes of the podcasts that were used last. They come in one file for all of a podcast's episodes, so this saves
    /// downloading it again for each one.
    private static let latestShowNotes = OSAllocatedUnfairLock(initialState: [(podcastUuid: String, showNotes: PodcastShowNotes)]())

    public init() {}

    /// The answers are remembered in `RepeatEpisodeStore`, but not for an episode that only counts as new because the models can't judge it
    public func check(podcastUuid: String, episodeUuid: String, title: String?, released: Date?) async -> RepeatCheckResult {
        if let isRepeat = RepeatEpisodeStore.shared.isRepeat(episodeUuid: episodeUuid) {
            return isRepeat ? .isRepeat : .isNew
        }

        do {
            let podcast = try await Self.loadShowNotes(podcastUuid: podcastUuid, episodeUuid: episodeUuid)
            guard let showNotes = podcast.episodes[episodeUuid] else {
                let result = Self.resultWithoutShowNotes(released: released)
                FileLog.shared.addMessage("RepeatEpisodeChecker: there are no show notes for \(episodeUuid), \(result == .tryLater ? "trying again later" : "treating it as new")")
                return result
            }

            let episode = EpisodeShowNotes(title: title ?? showNotes.title, released: released ?? showNotes.released, text: showNotes.text)
            var reason = RepeatEpisodeEvidence.reason(episode: episode, in: podcast)
            if reason == nil {
                let copies = try await Self.copies(of: episode, in: podcast, podcastUuid: podcastUuid)
                if let own = EpisodeCopy(episodeUuid: episodeUuid, podcastUuid: podcastUuid, released: episode.released) {
                    RepeatEpisodeStore.shared.save(copies: copies, of: own)
                }
                if RepeatEpisodeStore.shared.isRepeat(episodeUuid: episodeUuid) == true {
                    // Only for as long as the listener has the other copy, so this isn't saved as the answer
                    FileLog.shared.addMessage("RepeatEpisodeChecker: \(episodeUuid) \(episode.title) is a repeat, the listener has it from another podcast")
                    return .isRepeat
                }
                reason = try await RepeatEpisodeModels.current.reason(episode: episode)
            }
            FileLog.shared.addMessage("RepeatEpisodeChecker: \(episodeUuid) \(episode.title) is \(reason.map { "a repeat: \($0)" } ?? "new")")
            RepeatEpisodeStore.shared.save(isRepeat: reason != nil, reason: reason, episodeUuid: episodeUuid)
            return reason == nil ? .isNew : .isRepeat
        } catch let failure as RepeatEpisodeModels.Failure where !failure.canTryLater {
            FileLog.shared.addMessage("RepeatEpisodeChecker: treating \(episodeUuid) as new, \(failure.message)")
            return .isNew
        } catch {
            FileLog.shared.addMessage("RepeatEpisodeChecker: couldn't check \(episodeUuid), trying again later: \(error)")
            return .tryLater
        }
    }

    /// Show notes can come a while after the episode. Older episodes never get them, since the server only has those of the podcast's latest ones.
    static func resultWithoutShowNotes(released: Date?) -> RepeatCheckResult {
        guard let released, -released.timeIntervalSinceNow > RefreshOperation.maxWaitForRepeatCheck else { return .tryLater }

        return .isNew
    }

    /// The same episode in other podcasts that the app knows
    private static func copies(of episode: EpisodeShowNotes, in podcast: PodcastShowNotes, podcastUuid: String) async throws -> [EpisodeCopy] {
        var copies: [EpisodeCopy] = []
        for other in episodesWithSimilarTitle(to: episode, in: podcast, podcastUuid: podcastUuid) {
            let otherPodcast = try await loadShowNotes(podcastUuid: other.podcastUuid, episodeUuid: other.uuid)
            if let showNotes = otherPodcast.episodes[other.uuid], podcast.isSame(episode, showNotes, from: otherPodcast),
               let copy = EpisodeCopy(episodeUuid: other.uuid, podcastUuid: other.podcastUuid, released: other.publishedDate ?? showNotes.released) {
                copies.append(copy)
            }
        }
        return copies
    }

    /// The episodes of other podcasts that have the two most distinctive words of the title, so that only the show notes of those
    /// podcasts need to be loaded
    static func episodesWithSimilarTitle(to episode: EpisodeShowNotes, in podcast: PodcastShowNotes, podcastUuid: String) -> [Episode] {
        let words = podcast.distinctiveTitleWords(of: episode).prefix(2)
        guard !words.isEmpty else { return [] }

        return DataManager.shared.findEpisodesWhere(
            customWhere: (words.map { _ in "title LIKE ?" } + ["podcastUuid != ?"]).joined(separator: " AND "),
            arguments: words.map { "%\($0)%" } + [podcastUuid]
        )
    }

    private static func loadShowNotes(podcastUuid: String, episodeUuid: String) async throws -> PodcastShowNotes {
        let latest = latestShowNotes.withLock { $0.first { $0.podcastUuid == podcastUuid }?.showNotes }
        if let latest, latest.episodes[episodeUuid] != nil { return latest }

        let archive = ShowNotesArchive.shared
        let saved = await archive.showNotes(podcastUuid: podcastUuid)
        let loaded = if let saved, saved.episodes[episodeUuid]?.text.isEmpty == false {
            saved
        } else {
            await archive.add(try await download(podcastUuid: podcastUuid), podcastUuid: podcastUuid)
        }
        latestShowNotes.withLock { $0 = Array(([(podcastUuid, loaded)] + $0.filter { $0.podcastUuid != podcastUuid }).prefix(3)) }
        return loaded
    }

    private static func download(podcastUuid: String) async throws -> PodcastShowNotes {
        showNotes(fromPodcastShowInfo: try await showInfoRetriever.loadShowInfoData(for: podcastUuid))
    }

    /// Keeps the show notes of the episodes in the listening history, to compare later episodes with
    static func saveShowNotesOfListeningHistory() async {
        await ShowNotesArchive.shared.saveListeningHistory { try await download(podcastUuid: $0) }
        await ShowNotesArchive.shared.sync()
    }

    /// Only for an app with an entitlement for this iCloud container
    public static func keepShowNotesInICloud(containerIdentifier: String) {
        Task {
            await ShowNotesArchive.shared.use(ICloudShowNotes(containerIdentifier: containerIdentifier))
        }
    }

    /// Each episode's show notes by its uuid, from the show notes endpoint's JSON for the whole podcast
    static func showNotes(fromPodcastShowInfo data: Data) -> PodcastShowNotes {
        let showInfo = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let episodes = (showInfo?["podcast"] as? [String: Any])?["episodes"] as? [[String: Any]] ?? []
        return PodcastShowNotes(episodes: episodes.reduce(into: [:]) { result, episode in
            guard let uuid = episode["uuid"] as? String else { return }
            result[uuid] = EpisodeShowNotes(
                title: episode["title"] as? String ?? "",
                released: (episode["published"] as? String).flatMap { try? Date($0, strategy: .iso8601) },
                text: plainText(fromHtml: episode["show_notes"] as? String ?? "")
            )
        })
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
