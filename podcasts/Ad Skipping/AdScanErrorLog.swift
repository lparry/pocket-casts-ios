import Foundation

/// Something that went wrong while scanning an episode, kept so the episode's Ad Zapping section can show it
struct AdScanError: Codable, Equatable {
    enum Step: String, Codable {
        case transcribing
        case findingAds
        /// Finding the ads in the first few minutes, while the rest is transcribed
        case earlyScan
    }

    let step: Step
    let message: String
    /// When it last happened
    var lastAt: Date
    /// How many times in a row it happened, since a failure that may clear up, like no network, is tried again
    var count: Int = 1
}

/// Keeps every error each episode's scans have hit, newest last, as JSON in Application Support. The same error again
/// straight after is counted on the last one, so retries don't fill the list.
final class AdScanErrorLog {
    private let directory: URL
    private let fileManager: FileManager
    /// Read once for each episode, since the episode's section asks again whenever a scan's status changes
    private var cache: [String: [AdScanError]] = [:]

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directory = directory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AdSkipping/Errors", isDirectory: true)
    }

    func errors(for episodeUuid: String) -> [AdScanError] {
        if let cached = cache[episodeUuid] {
            return cached
        }
        let errors = (try? Data(contentsOf: fileURL(for: episodeUuid))).flatMap { try? JSONDecoder().decode([AdScanError].self, from: $0) } ?? []
        cache[episodeUuid] = errors
        return errors
    }

    func record(_ step: AdScanError.Step, message: String, for episodeUuid: String, at date: Date = Date()) {
        var errors = errors(for: episodeUuid)
        if var last = errors.last, last.step == step, last.message == message {
            last.lastAt = date
            last.count += 1
            errors[errors.count - 1] = last
        } else {
            errors.append(AdScanError(step: step, message: message, lastAt: date))
        }
        cache[episodeUuid] = errors

        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(errors).write(to: fileURL(for: episodeUuid), options: .atomic)
    }

    func remove(_ episodeUuid: String) {
        cache[episodeUuid] = []
        try? fileManager.removeItem(at: fileURL(for: episodeUuid))
    }

    /// Deletes the errors of every episode but these
    func removeAll(except episodeUuids: Set<String>) {
        for episodeUuid in self.episodeUuids() where !episodeUuids.contains(episodeUuid) {
            remove(episodeUuid)
        }
    }

    /// Every episode with a saved error
    func episodeUuids() -> Set<String> {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return Set(files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent })
    }

    private func fileURL(for episodeUuid: String) -> URL {
        directory.appendingPathComponent(episodeUuid).appendingPathExtension("json")
    }
}
