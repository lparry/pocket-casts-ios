import Foundation
import os
import PocketCastsUtils

/// Persists each episode's `EpisodeAdAnalysis` as JSON in Application Support.
///
/// Playback asks for spans on every progress tick, so lookups are served from memory after the first read.
final class AdSpanStore {
    private let directory: URL
    private let fileManager: FileManager
    private let cache = OSAllocatedUnfairLock<[String: EpisodeAdAnalysis?]>(initialState: [:])

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directory = directory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AdSkipping", isDirectory: true)
    }

    func analysis(for episodeUuid: String) -> EpisodeAdAnalysis? {
        if let cached = cache.withLock({ $0[episodeUuid] }) {
            return cached
        }

        let analysis = load(episodeUuid)
        cache.withLock { $0[episodeUuid] = .some(analysis) }
        return analysis
    }

    func save(_ analysis: EpisodeAdAnalysis) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(analysis)
        try data.write(to: fileURL(for: analysis.episodeUuid), options: .atomic)
        cache.withLock { $0[analysis.episodeUuid] = .some(analysis) }
    }

    func remove(_ episodeUuid: String) {
        try? fileManager.removeItem(at: fileURL(for: episodeUuid))
        cache.withLock { $0[episodeUuid] = .some(nil) }
    }

    /// Deletes the analyses of every episode but these
    func removeAll(except episodeUuids: Set<String>) {
        for episodeUuid in self.episodeUuids() where !episodeUuids.contains(episodeUuid) {
            remove(episodeUuid)
        }
    }

    /// Every episode with a saved analysis
    func episodeUuids() -> Set<String> {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return Set(files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent })
    }

    private func load(_ episodeUuid: String) -> EpisodeAdAnalysis? {
        guard let data = try? Data(contentsOf: fileURL(for: episodeUuid)) else { return nil }

        guard let analysis = try? JSONDecoder().decode(EpisodeAdAnalysis.self, from: data), Self.isUsable(analysis) else {
            FileLog.shared.addMessage("AdSpanStore: discarding unreadable analysis for \(episodeUuid)")
            return nil
        }

        return analysis
    }

    /// Older analyses are kept, and skipped, until they're scanned again (see `EpisodeAdAnalysis.isDueRescan`).
    /// Version 2 analyses could fall back to the on-device model when OpenRouter couldn't be reached, so only those found by
    /// OpenRouter are kept. The rest are scanned again straight away, reusing their transcripts.
    static func isUsable(_ analysis: EpisodeAdAnalysis) -> Bool {
        (EpisodeAdAnalysis.oldestUsableVersion...EpisodeAdAnalysis.currentVersion).contains(analysis.version)
            || (analysis.version == 2 && analysis.classifier.hasPrefix(OpenRouterAdClassifier.identifierPrefix))
    }

    private func fileURL(for episodeUuid: String) -> URL {
        directory.appendingPathComponent(episodeUuid).appendingPathExtension("json")
    }
}

/// Why a download couldn't be scanned, kept across launches so a scan that will only fail again isn't repeated and paid for
struct AdScanFailure: Codable, Equatable {
    /// The size of the download that failed, so a re-download is tried again
    let audioFileSize: UInt64?
    /// The classifiers that were tried, so changing the model or key tries again
    let classifiers: String
    let message: String
    let failedAt: Date

    /// Whether scanning this file with these classifiers would only fail the same way again
    func matches(audioFileSize: UInt64?, classifiers: String) -> Bool {
        self.audioFileSize == audioFileSize && self.classifiers == classifiers
    }
}

/// Persists each episode's `AdScanFailure` as JSON in Application Support
final class AdScanFailureStore {
    private let directory: URL
    private let fileManager: FileManager

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directory = directory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AdSkipping/Failures", isDirectory: true)
    }

    func failure(for episodeUuid: String) -> AdScanFailure? {
        guard let data = try? Data(contentsOf: fileURL(for: episodeUuid)) else { return nil }
        return try? JSONDecoder().decode(AdScanFailure.self, from: data)
    }

    func save(_ failure: AdScanFailure, for episodeUuid: String) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(failure).write(to: fileURL(for: episodeUuid), options: .atomic)
    }

    func remove(_ episodeUuid: String) {
        try? fileManager.removeItem(at: fileURL(for: episodeUuid))
    }

    /// Deletes the failures of every episode but these
    func removeAll(except episodeUuids: Set<String>) {
        for episodeUuid in self.episodeUuids() where !episodeUuids.contains(episodeUuid) {
            remove(episodeUuid)
        }
    }

    /// Every episode with a saved failure
    func episodeUuids() -> Set<String> {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return Set(files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent })
    }

    private func fileURL(for episodeUuid: String) -> URL {
        directory.appendingPathComponent(episodeUuid).appendingPathExtension("json")
    }
}

/// Keeps each download's transcript, so a rescan only reruns the classifier and never the slow transcription
final class TranscriptStore {
    /// Bump when the transcript itself changes, which is the only time a download needs transcribing again
    static let formatVersion = 1

    private struct StoredTranscript: Codable {
        let formatVersion: Int
        let audioFileSize: UInt64?
        let audioDuration: TimeInterval?
        let segments: [TranscriptSegment]
    }

    private let directory: URL
    private let fileManager: FileManager

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directory = directory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AdSkipping/Transcripts", isDirectory: true)
    }

    /// The saved transcript, if it was made from a file of this size in the current format
    func transcript(for episodeUuid: String, audioFileSize: UInt64?) -> (segments: [TranscriptSegment], audioDuration: TimeInterval?)? {
        if let stored = load(fileURL(for: episodeUuid, audioFileSize: audioFileSize), audioFileSize: audioFileSize) {
            return (stored.segments, stored.audioDuration)
        }

        // Transcripts used to be saved without the file size in their name, so move a matching one across
        let legacyURL = legacyFileURL(for: episodeUuid)
        guard let stored = load(legacyURL, audioFileSize: audioFileSize) else { return nil }
        try? fileManager.moveItem(at: legacyURL, to: fileURL(for: episodeUuid, audioFileSize: audioFileSize))
        return (stored.segments, stored.audioDuration)
    }

    /// Whether there's a transcript for a file of this size, without reading it. One saved before the size was in its
    /// name counts, and is checked properly when it's read.
    func hasTranscript(for episodeUuid: String, audioFileSize: UInt64?) -> Bool {
        fileManager.fileExists(atPath: fileURL(for: episodeUuid, audioFileSize: audioFileSize).path)
            || fileManager.fileExists(atPath: legacyFileURL(for: episodeUuid).path)
    }

    /// The saved transcript of whichever download it was made from, for when the download has gone and its size with it.
    /// Only one is kept for each episode, so it's the latest.
    func latestTranscript(for episodeUuid: String) -> [TranscriptSegment]? {
        for file in files() where Self.episodeUuid(of: file) == episodeUuid {
            if let data = try? Data(contentsOf: file),
               let stored = try? JSONDecoder().decode(StoredTranscript.self, from: data),
               stored.formatVersion == Self.formatVersion {
                return stored.segments
            }
        }
        return nil
    }

    func save(_ segments: [TranscriptSegment], for episodeUuid: String, audioFileSize: UInt64?, audioDuration: TimeInterval?) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let stored = StoredTranscript(formatVersion: Self.formatVersion, audioFileSize: audioFileSize, audioDuration: audioDuration, segments: segments)
        let url = fileURL(for: episodeUuid, audioFileSize: audioFileSize)
        try JSONEncoder().encode(stored).write(to: url, options: .atomic)

        // Only the transcript of the file on disk is any use
        for file in files() where Self.episodeUuid(of: file) == episodeUuid && file.lastPathComponent != url.lastPathComponent {
            try? fileManager.removeItem(at: file)
        }
    }

    /// Deletes the transcripts of every episode but these
    func removeAll(except episodeUuids: Set<String>) {
        for file in files() where !episodeUuids.contains(Self.episodeUuid(of: file)) {
            try? fileManager.removeItem(at: file)
        }
    }

    /// Every episode with a saved transcript
    func episodeUuids() -> Set<String> {
        Set(files().map(Self.episodeUuid(of:)))
    }

    /// Renames transcripts saved before the file size was in their name, so `hasTranscript` can tell which file they're for
    func migrateLegacyFiles() {
        for file in files() where !file.deletingPathExtension().lastPathComponent.contains(".") {
            let episodeUuid = Self.episodeUuid(of: file)
            if let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(StoredTranscript.self, from: data) {
                try? fileManager.moveItem(at: file, to: fileURL(for: episodeUuid, audioFileSize: stored.audioFileSize))
            } else {
                try? fileManager.removeItem(at: file)
            }
        }
    }

    private func load(_ url: URL, audioFileSize: UInt64?) -> StoredTranscript? {
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(StoredTranscript.self, from: data),
              stored.formatVersion == Self.formatVersion,
              stored.audioFileSize == audioFileSize
        else {
            return nil
        }
        return stored
    }

    private func files() -> [URL] {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
    }

    /// Files are named `uuid.size.json`, or `uuid.json` from before the size was included
    private static func episodeUuid(of file: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent
        return name.split(separator: ".", maxSplits: 1).first.map(String.init) ?? name
    }

    private func fileURL(for episodeUuid: String, audioFileSize: UInt64?) -> URL {
        directory.appendingPathComponent("\(episodeUuid).\(audioFileSize.map(String.init) ?? "unknown")").appendingPathExtension("json")
    }

    private func legacyFileURL(for episodeUuid: String) -> URL {
        directory.appendingPathComponent(episodeUuid).appendingPathExtension("json")
    }
}

/// When each episode with Ad Zapping data stopped being downloaded, because it was archived or its download was deleted.
/// Its analysis, transcript and failure are kept for `keepFor` after that, so they can still be looked at, then deleted.
final class AdDataRetention {
    static let keepFor: TimeInterval = 24 * 60 * 60

    private let fileURL: URL
    private let fileManager: FileManager
    private let removedDates: OSAllocatedUnfairLock<[String: Date]>

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let directory = directory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AdSkipping", isDirectory: true)
        fileURL = directory.appendingPathComponent("NoLongerDownloaded.plist")
        let saved = (try? Data(contentsOf: fileURL)).flatMap { try? PropertyListDecoder().decode([String: Date].self, from: $0) } ?? [:]
        removedDates = OSAllocatedUnfairLock(initialState: saved)
    }

    /// When the episode stopped being downloaded, if it has
    func removedAt(_ episodeUuid: String) -> Date? {
        removedDates.withLock { $0[episodeUuid] }
    }

    /// Whether data for an episode that isn't downloaded is still kept. One that isn't recorded yet has only just gone.
    func isKept(_ episodeUuid: String, now: Date = Date()) -> Bool {
        removedAt(episodeUuid).map { now.timeIntervalSince($0) < Self.keepFor } ?? true
    }

    /// Notes when an episode stopped being downloaded, unless it already was
    func recordRemoved(_ episodeUuid: String, at date: Date = Date()) {
        update { dates in
            guard dates[episodeUuid] == nil else { return false }
            dates[episodeUuid] = date
            return true
        }
    }

    /// The episode is downloaded again, so its data is no longer due to be deleted
    func clear(_ episodeUuid: String) {
        update { $0.removeValue(forKey: episodeUuid) != nil }
    }

    /// The episodes whose data should be kept: the downloaded ones, and the rest for `keepFor` after they stopped being
    /// downloaded. Any not downloaded without a time yet are recorded as stopping now, and the rest are forgotten.
    func keptEpisodes(downloaded: Set<String>, withData: Set<String>, now: Date = Date()) -> Set<String> {
        var kept = downloaded
        update { dates in
            let before = dates
            for episodeUuid in withData.subtracting(downloaded) where dates[episodeUuid] == nil {
                dates[episodeUuid] = now
            }
            dates = dates.filter { episodeUuid, removedAt in
                !downloaded.contains(episodeUuid) && withData.contains(episodeUuid) && now.timeIntervalSince(removedAt) < Self.keepFor
            }
            kept.formUnion(dates.keys)
            return dates != before
        }
        return kept
    }

    /// Saves the dates when `change` says it changed them
    private func update(_ change: (inout [String: Date]) -> Bool) {
        let changed = removedDates.withLock { dates -> [String: Date]? in
            change(&dates) ? dates : nil
        }
        guard let changed else { return }

        try? fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PropertyListEncoder().encode(changed).write(to: fileURL, options: .atomic)
    }
}
