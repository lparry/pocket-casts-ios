import Foundation
import PocketCastsUtils

extension ShowNotesArchive {
    private struct SyncState: Codable {
        var account: String
        var token: Data?
    }

    /// Gets the show notes that other devices or an earlier install kept, and then uploads the podcasts that have something new
    func sync() async {
        guard let cloud, !isSyncing else { return }

        isSyncing = true
        defer { isSyncing = false }

        FileLog.shared.addMessage("ShowNotesArchive: syncing with iCloud")
        do {
            guard let account = try await cloud.account() else {
                FileLog.shared.addMessage("ShowNotesArchive: not syncing, there's no iCloud account")
                return
            }

            if loadSyncState()?.account != account {
                try startOver(account: account)
            }
            do {
                try await download(from: cloud)
            } catch is ShowNotesCloudWasReset {
                try startOver(account: account)
                try await download(from: cloud)
            }
            try await upload(to: cloud)
            FileLog.shared.addMessage("ShowNotesArchive: finished syncing with iCloud")
        } catch {
            FileLog.shared.addMessage("ShowNotesArchive: couldn't finish syncing, trying again after the next refresh: \(error)")
        }
    }

    private func download(from cloud: ShowNotesCloud) async throws {
        guard var state = loadSyncState() else { return }

        let changes = try await cloud.changes(since: state.token)
        let changed = changes.versions.filter { load($0.key)?.cloudVersion != $0.value }
        for (podcastUuid, version) in changed {
            let theirs = try JSONDecoder().decode(Podcast.self, from: try await cloud.download(podcastUuid: podcastUuid))
            let ours = load(podcastUuid)
            // Theirs win when both have an episode, or two devices would keep replacing each other's
            let episodes = (ours?.episodes ?? [:]).merging(theirs.episodes) { $1.text.isEmpty ? $0 : $1 }
            try write(
                Podcast(downloaded: ours?.downloaded ?? theirs.downloaded, episodes: episodes, cloudVersion: episodes == theirs.episodes ? version : nil),
                podcastUuid: podcastUuid
            )
        }
        // Only now, so that a podcast that couldn't be downloaded is tried again
        state.token = changes.token
        try saveSyncState(state)
        if !changed.isEmpty {
            FileLog.shared.addMessage("ShowNotesArchive: downloaded \(changed.count) podcasts from iCloud")
        }
    }

    private func upload(to cloud: ShowNotesCloud) async throws {
        let changed = podcastUuids().filter { load($0)?.cloudVersion == nil }
        guard !changed.isEmpty else { return }

        var uploaded = 0
        FileLog.shared.addMessage("ShowNotesArchive: uploading \(changed.count) podcasts to iCloud")
        // Also when it fails halfway
        defer { FileLog.shared.addMessage("ShowNotesArchive: uploaded \(uploaded) podcasts to iCloud") }
        for podcastUuid in changed {
            guard let podcast = load(podcastUuid) else { continue }

            let version = UUID().uuidString
            try await cloud.upload(try JSONEncoder().encode(podcast), version: version, podcastUuid: podcastUuid)
            uploaded += 1
            // More could have been added during the upload
            if var latest = load(podcastUuid), latest.episodes == podcast.episodes {
                latest.cloudVersion = version
                try write(latest, podcastUuid: podcastUuid)
            }
        }
    }

    /// Nothing counts as uploaded in a new account
    private func startOver(account: String) throws {
        for podcastUuid in podcastUuids() {
            guard var podcast = load(podcastUuid), podcast.cloudVersion != nil else { continue }

            podcast.cloudVersion = nil
            try write(podcast, podcastUuid: podcastUuid)
        }
        try saveSyncState(SyncState(account: account, token: nil))
    }

    // MARK: - Files

    private var syncStateURL: URL { folder.appending(path: "icloud.plist") }

    private func loadSyncState() -> SyncState? {
        (try? Data(contentsOf: syncStateURL)).flatMap { try? PropertyListDecoder().decode(SyncState.self, from: $0) }
    }

    private func saveSyncState(_ state: SyncState) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PropertyListEncoder().encode(state).write(to: syncStateURL, options: .atomic)
    }

    private func podcastUuids() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }
}
