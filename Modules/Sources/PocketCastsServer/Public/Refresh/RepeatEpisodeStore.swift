import Foundation
import os
import PocketCastsUtils

/// What made an episode a repeat, to show to the listener
public struct RepeatReason: Codable, Equatable, Sendable {
    /// From the episode's title or show notes
    public let sentences: [String]
    /// When an earlier episode with the same title and similar show notes was released, if that's what made this one a repeat
    public let earlierRelease: Date?
    /// The model on OpenRouter that decided it from the sentences, nil when they were clear without one
    public let model: String?

    public init(sentences: [String], earlierRelease: Date? = nil, model: String? = nil) {
        self.sentences = sentences
        self.earlierRelease = earlierRelease
        self.model = model
    }
}

/// Remembers on this device which episodes were found to be repeats and which weren't, so that each is only checked once
public final class RepeatEpisodeStore: Sendable {
    /// Posted on the main thread with the episode's uuid when it's found to be a repeat
    public static let repeatFound = Notification.Name("PCEpisodeRepeatFound")

    public static let shared = RepeatEpisodeStore(fileURL: URL.applicationSupportDirectory.appending(path: "repeat-episodes.json"))

    /// Raise this when the rules in `RepeatEpisodeEvidence`, the prompts in `RepeatEpisodeModels` or the saved reasons change, so that episodes are checked again
    private static let rulesVersion = 7

    private struct Contents: Codable {
        var rulesVersion = RepeatEpisodeStore.rulesVersion
        var episodes: [String: Bool] = [:]
        var reasons: [String: RepeatReason] = [:]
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

    /// nil when the episode hasn't been checked
    public func isRepeat(episodeUuid: String) -> Bool? {
        contents.withLock { $0.episodes[episodeUuid] }
    }

    /// nil when the episode isn't a repeat
    public func repeatReason(episodeUuid: String) -> RepeatReason? {
        contents.withLock { $0.reasons[episodeUuid] }
    }

    public func save(isRepeat: Bool, reason: RepeatReason? = nil, episodeUuid: String) {
        contents.withLock { contents in
            contents.episodes[episodeUuid] = isRepeat
            contents.reasons[episodeUuid] = isRepeat ? reason : nil
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(contents).write(to: fileURL, options: .atomic)
            } catch {
                FileLog.shared.addMessage("RepeatEpisodeStore: couldn't save: \(error)")
            }
        }
        if isRepeat {
            NotificationCenter.postOnMainThread(notification: Self.repeatFound, object: episodeUuid)
        }
    }
}
