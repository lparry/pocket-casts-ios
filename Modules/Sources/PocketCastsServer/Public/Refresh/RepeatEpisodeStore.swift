import Foundation
import os
import PocketCastsUtils

/// Remembers on this device which episodes were found to be repeats and which weren't, so that each is only checked once
public final class RepeatEpisodeStore: Sendable {
    /// Posted on the main thread with the episode's uuid when it's found to be a repeat
    public static let repeatFound = Notification.Name("PCEpisodeRepeatFound")

    public static let shared = RepeatEpisodeStore(fileURL: URL.applicationSupportDirectory.appending(path: "repeat-episodes.json"))

    private struct Contents: Codable {
        var promptVersion = RepeatEpisodePrompt.version
        var episodes: [String: Bool] = [:]
    }

    private let fileURL: URL
    private let contents: OSAllocatedUnfairLock<Contents>

    init(fileURL: URL) {
        self.fileURL = fileURL
        let saved = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) }
        // Answers to an older prompt are checked again
        let current = saved.flatMap { $0.promptVersion == RepeatEpisodePrompt.version ? $0 : nil }
        contents = OSAllocatedUnfairLock(initialState: current ?? Contents())
    }

    /// nil when the episode hasn't been checked
    public func isRepeat(episodeUuid: String) -> Bool? {
        contents.withLock { $0.episodes[episodeUuid] }
    }

    public func save(isRepeat: Bool, episodeUuid: String) {
        contents.withLock { contents in
            contents.episodes[episodeUuid] = isRepeat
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
