import Foundation
import os
import PocketCastsDataModel
import PocketCastsUtils

/// What made an episode a repeat, to show to the listener
public struct RepeatReason: Codable, Equatable, Sendable {
    /// From the episode's title or show notes
    public let sentences: [String]
    /// When another episode with much the same title and show notes was released, if that's what made this one a repeat
    public let earlierRelease: Date?
    /// The title of the podcast that the other episode is from, nil when it's the same podcast
    public let podcast: String?
    /// The model on OpenRouter that decided it from the sentences, nil when they were clear without one
    public let model: String?

    public init(sentences: [String], earlierRelease: Date? = nil, podcast: String? = nil, model: String? = nil) {
        self.sentences = sentences
        self.earlierRelease = earlierRelease
        self.podcast = podcast
        self.model = model
    }
}

/// The same episode in another podcast
struct EpisodeCopy: Codable, Equatable {
    let episodeUuid: String
    let podcastUuid: String
    let released: Date

    init?(episodeUuid: String, podcastUuid: String, released: Date?) {
        guard let released else { return nil }

        self.episodeUuid = episodeUuid
        self.podcastUuid = podcastUuid
        self.released = released
    }
}

/// Remembers on this device which episodes were found to be repeats and which weren't, so that each is only checked once
public final class RepeatEpisodeStore: Sendable {
    /// Posted on the main thread with the episode's uuid when it's found to be a repeat
    public static let repeatFound = Notification.Name("PCEpisodeRepeatFound")

    public static let shared = RepeatEpisodeStore(fileURL: URL.applicationSupportDirectory.appending(path: "repeat-episodes.json"))

    /// Raise this when the rules in `RepeatEpisodeEvidence`, the prompts in `RepeatEpisodeModels` or the saved reasons change, so that episodes are checked again
    private static let rulesVersion = 8

    private struct Contents: Codable {
        var rulesVersion = RepeatEpisodeStore.rulesVersion
        var episodes: [String: Bool] = [:]
        var reasons: [String: RepeatReason] = [:]
        /// By the uuid of each episode that other podcasts have too, with the episode's own entry first
        var copies: [String: [EpisodeCopy]] = [:]
    }

    private let fileURL: URL
    private let contents: OSAllocatedUnfairLock<Contents>

    init(fileURL: URL) {
        self.fileURL = fileURL
        let saved = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) }
        // Answers from older rules are checked again
        let current = saved.flatMap { $0.rulesVersion == Self.rulesVersion ? $0 : nil }
        contents = OSAllocatedUnfairLock(initialState: current ?? Contents())
    }

    /// nil when the episode hasn't been checked. This can change while the listener has the same episode from another podcast.
    public func isRepeat(episodeUuid: String) -> Bool? {
        let saved = contents.withLock { $0.episodes[episodeUuid] }
        return saved == true || copyThatListenerHas(of: episodeUuid) != nil ? true : saved
    }

    /// nil when the episode isn't a repeat
    public func repeatReason(episodeUuid: String) -> RepeatReason? {
        if let reason = contents.withLock({ $0.reasons[episodeUuid] }) { return reason }

        return copyThatListenerHas(of: episodeUuid).map { copy in
            let podcast = DataManager.shared.findPodcast(uuid: copy.podcastUuid, includeUnsubscribed: true)
            return RepeatReason(sentences: [], earlierRelease: copy.released, podcast: podcast?.title ?? "")
        }
    }

    // MARK: - Other podcasts

    /// Remembers the copies for each of the episodes, since either one can turn out to be the one that the listener has
    func save(copies: [EpisodeCopy], of episode: EpisodeCopy) {
        guard !copies.isEmpty else { return }

        contents.withLock { contents in
            contents.copies[episode.episodeUuid] = [episode] + copies
            for copy in copies {
                let known = (contents.copies[copy.episodeUuid] ?? [copy]).filter { $0.episodeUuid != episode.episodeUuid }
                contents.copies[copy.episodeUuid] = known + [episode]
            }
            write(contents)
        }
        for uuid in [episode.episodeUuid] + copies.map(\.episodeUuid) where copyThatListenerHas(of: uuid) != nil {
            NotificationCenter.postOnMainThread(notification: Self.repeatFound, object: uuid)
        }
    }

    /// The copy of the episode that's in Up Next or the listening history. When the listener has both, only the one that was
    /// released later is the repeat, or just one of them if they were released at the same time.
    private func copyThatListenerHas(of episodeUuid: String) -> EpisodeCopy? {
        guard let copies = contents.withLock({ $0.copies[episodeUuid] }), let episode = copies.first else { return nil }

        let copiesInUse = copies.dropFirst().filter { listenerHas($0.episodeUuid) }
        guard !copiesInUse.isEmpty else { return nil }

        return listenerHas(episodeUuid) ? copiesInUse.first { ($0.released, $0.episodeUuid) < (episode.released, episode.episodeUuid) } : copiesInUse.first
    }

    private func listenerHas(_ episodeUuid: String) -> Bool {
        guard let episode = DataManager.shared.findEpisode(uuid: episodeUuid) else { return false }

        return (episode.lastPlaybackInteractionDate?.timeIntervalSince1970 ?? 0) > 0 || ServerConfig.shared.playbackDelegate?.inUpNext(episode: episode) == true
    }

    // MARK: - Saving

    public func save(isRepeat: Bool, reason: RepeatReason? = nil, episodeUuid: String) {
        contents.withLock { contents in
            contents.episodes[episodeUuid] = isRepeat
            contents.reasons[episodeUuid] = isRepeat ? reason : nil
            write(contents)
        }
        if isRepeat {
            NotificationCenter.postOnMainThread(notification: Self.repeatFound, object: episodeUuid)
        }
    }

    private func write(_ contents: Contents) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(contents).write(to: fileURL, options: .atomic)
        } catch {
            FileLog.shared.addMessage("RepeatEpisodeStore: couldn't save: \(error)")
        }
    }
}
