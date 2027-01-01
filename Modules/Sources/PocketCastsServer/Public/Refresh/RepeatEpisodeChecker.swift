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

/// Tells from the show notes of an episode and of the podcast's other episodes whether it's a repeat of an earlier episode. Fixed
/// rules find the clear ones, and `RepeatEpisodeModels` judges the rest.
public struct RepeatEpisodeChecker: RepeatEpisodeChecking {
    private static let showInfoRetriever = ShowInfoDataRetriever()

    /// The show notes of the podcast that was checked last. They come in one file for all of its episodes, so this saves
    /// downloading it again for each one.
    private static let latestShowNotes = OSAllocatedUnfairLock(initialState: (podcastUuid: "", episodes: [String: EpisodeShowNotes]()))

    public init() {}

    /// The answers are remembered in `RepeatEpisodeStore`, but not for an episode that only counts as new because the models can't judge it
    public func check(podcastUuid: String, episodeUuid: String, title: String?, released: Date?) async -> RepeatCheckResult {
        if let isRepeat = RepeatEpisodeStore.shared.isRepeat(episodeUuid: episodeUuid) {
            return isRepeat ? .isRepeat : .isNew
        }

        do {
            let episodes = try await Self.loadShowNotes(podcastUuid: podcastUuid, episodeUuid: episodeUuid)
            guard let showNotes = episodes[episodeUuid] else {
                // They can come a while after the episode
                FileLog.shared.addMessage("RepeatEpisodeChecker: there are no show notes for \(episodeUuid) yet, trying again later")
                return .tryLater
            }

            let episode = EpisodeShowNotes(title: title ?? showNotes.title, released: released ?? showNotes.released, text: showNotes.text)
            let reason = if let clearReason = RepeatEpisodeEvidence.reason(episode: episode, others: episodes.values) {
                clearReason
            } else {
                try await RepeatEpisodeModels.current.reason(episode: episode)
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

    private static func loadShowNotes(podcastUuid: String, episodeUuid: String) async throws -> [String: EpisodeShowNotes] {
        let latest = latestShowNotes.withLock { $0.podcastUuid == podcastUuid ? $0.episodes : [:] }
        if latest[episodeUuid] != nil { return latest }

        let episodes = showNotes(fromPodcastShowInfo: try await showInfoRetriever.loadShowInfoData(for: podcastUuid))
        latestShowNotes.withLock { $0 = (podcastUuid, episodes) }
        return episodes
    }

    /// Each episode's show notes by its uuid, from the show notes endpoint's JSON for the whole podcast
    static func showNotes(fromPodcastShowInfo data: Data) -> [String: EpisodeShowNotes] {
        let showInfo = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let episodes = (showInfo?["podcast"] as? [String: Any])?["episodes"] as? [[String: Any]] ?? []
        return episodes.reduce(into: [:]) { result, episode in
            guard let uuid = episode["uuid"] as? String else { return }
            result[uuid] = EpisodeShowNotes(
                title: episode["title"] as? String ?? "",
                released: (episode["published"] as? String).flatMap { try? Date($0, strategy: .iso8601) },
                text: plainText(fromHtml: episode["show_notes"] as? String ?? "")
            )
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
