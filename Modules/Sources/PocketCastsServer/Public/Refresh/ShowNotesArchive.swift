import Foundation
import PocketCastsDataModel
import PocketCastsUtils

/// Keeps the show notes of episodes on this device, in a file for each podcast. The server only has those of the episodes that are
/// still in the podcast's feed, which for some daily podcasts is less than a year, so a repeat of an older one couldn't be found.
///
/// Podcasts and episodes are stored by their uuids, which are the same on all devices.
actor ShowNotesArchive {
    static let shared = ShowNotesArchive(folder: URL.applicationSupportDirectory.appending(path: "show-notes"))

    struct Podcast: Codable {
        /// When the show notes were last downloaded
        var downloaded: Date
        var episodes: [String: Episode]
        /// The version in iCloud that has the same episodes, `nil` when it still needs to be uploaded
        var cloudVersion: String?
    }

    struct Episode: Codable, Equatable {
        let title: String
        let released: Date?
        let text: String
    }

    let folder: URL
    private(set) var cloud: ShowNotesCloud?
    var isSyncing = false
    private var isSavingHistory = false

    init(folder: URL, cloud: ShowNotesCloud? = nil) {
        self.folder = folder
        self.cloud = cloud
    }

    func use(_ cloud: ShowNotesCloud) {
        self.cloud = cloud
    }

    func showNotes(podcastUuid: String) -> PodcastShowNotes? {
        load(podcastUuid).map(Self.showNotes)
    }

    /// Adds what was downloaded to what's already there
    /// - Returns: All the show notes that are there now
    func add(_ downloaded: PodcastShowNotes, podcastUuid: String, date: Date = Date()) -> PodcastShowNotes {
        let saved = load(podcastUuid)
        // This happens when the server has a problem
        guard !downloaded.episodes.isEmpty else { return saved.map(Self.showNotes) ?? downloaded }

        let new = downloaded.episodes.mapValues { Episode(title: $0.title, released: $0.released, text: $0.text) }
        let episodes = (saved?.episodes ?? [:]).merging(new) { $1.text.isEmpty ? $0 : $1 }
        let podcast = Podcast(downloaded: date, episodes: episodes, cloudVersion: episodes == saved?.episodes ? saved?.cloudVersion : nil)
        save(podcast, podcastUuid: podcastUuid)
        return Self.showNotes(podcast)
    }

    // MARK: - Listening history

    /// Downloads the show notes of episodes in the listening history that aren't here yet, while the server still has them
    func saveListeningHistory(download: (String) async throws -> PodcastShowNotes) async {
        guard !isSavingHistory else { return }

        isSavingHistory = true
        defer { isSavingHistory = false }

        let podcastUuids = podcastsToDownload(history: DataManager.shared.findEpisodesWhere(customWhere: "lastPlaybackInteractionDate > 0", arguments: nil))
        guard !podcastUuids.isEmpty else { return }

        FileLog.shared.addMessage("ShowNotesArchive: saving the show notes of \(podcastUuids.count) podcasts in the listening history")
        for podcastUuid in podcastUuids {
            do {
                _ = add(try await download(podcastUuid), podcastUuid: podcastUuid)
            } catch {
                FileLog.shared.addMessage("ShowNotesArchive: couldn't download the show notes of \(podcastUuid), trying again after the next refresh: \(error)")
            }
        }
    }

    /// An episode that was played before the last download and still isn't here is one that the server doesn't have
    func podcastsToDownload(history: [PocketCastsDataModel.Episode]) -> [String] {
        Dictionary(grouping: history, by: \.podcastUuid).filter { podcastUuid, episodes in
            guard let podcast = load(podcastUuid) else { return true }

            return episodes.contains { podcast.episodes[$0.uuid] == nil && ($0.lastPlaybackInteractionDate ?? .distantPast) > podcast.downloaded }
        }.keys.sorted()
    }

    // MARK: - Files

    private static func showNotes(_ podcast: Podcast) -> PodcastShowNotes {
        PodcastShowNotes(episodes: podcast.episodes.mapValues { EpisodeShowNotes(title: $0.title, released: $0.released, text: $0.text) })
    }

    private func fileURL(_ podcastUuid: String) -> URL {
        folder.appending(path: "\(podcastUuid).json")
    }

    func load(_ podcastUuid: String) -> Podcast? {
        (try? Data(contentsOf: fileURL(podcastUuid))).flatMap { try? JSONDecoder().decode(Podcast.self, from: $0) }
    }

    func write(_ podcast: Podcast, podcastUuid: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(podcast).write(to: fileURL(podcastUuid), options: .atomic)
    }

    private func save(_ podcast: Podcast, podcastUuid: String) {
        do {
            try write(podcast, podcastUuid: podcastUuid)
        } catch {
            FileLog.shared.addMessage("ShowNotesArchive: couldn't save the show notes of \(podcastUuid): \(error)")
        }
    }
}
