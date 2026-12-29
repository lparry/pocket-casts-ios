import Foundation
import PocketCastsDataModel
import PocketCastsServer
import PocketCastsUtils

/// Zaps ads during playback. `PlaybackManager` calls in at a few points, so the rest of Ad Zapping's playback behaviour
/// lives here rather than in it.
final class AdZapPlayback {
    static let shared = AdZapPlayback()

    /// How often `PlaybackManager` reports progress, so a check is scheduled for an ad that starts in between
    private static let progressTickInterval: TimeInterval = 1

    private var playbackManager: PlaybackManager {
        .shared
    }

    /// A check for an ad that starts between progress ticks
    private var adSkipCheck: DispatchWorkItem?

    // MARK: - Hooks

    /// Call on every progress tick
    func progressTicked() {
        checkForAdSkip()
    }

    /// Call once the player is ready, since a short ident at the very start would be over by the first progress tick
    func playerReady() {
        DispatchQueue.main.async { [weak self] in
            self?.checkForAdSkip()
        }
    }

    /// Skipping back into or over an ad that was just zapped means the listener wants to hear it, which is the only way to
    /// say so from a car or headphones
    func skippedBack(from: TimeInterval, to: TimeInterval) {
        guard let episode = playbackManager.currentEpisode else { return }

        let unzapped = AdSkippingManager.shared.unzapAds(in: episode, skippingBackFrom: from, to: to)
        guard !unzapped.isEmpty else { return }

        AdZapStats.shared.removeZaps(of: unzapped, in: episode.uuid)
        FileLog.shared.addMessage("Un-zapped \(unzapped.count) ads skipping back from \(from) to \(to) in \(episode.uuid)")
        let title = unzapped.count == 1 ? L10n.adSkippingUnzapped : L10n.adSkippingUnzappedPlural(unzapped.count.localized())
        Task { @MainActor in
            Toast.show(title)
        }
    }

    /// Skipping forward in an ad that's being let play, like self-promotion with that kind switched off, goes to the end
    /// of the ad break, so it's easy to skip without zapping every ad of that kind. Returns whether it skipped.
    func skipForwardToEndOfAdBreak() -> Bool {
        let time = playbackManager.currentTime
        guard let episode = playbackManager.currentEpisode,
              let adEnd = AdSkippingManager.shared.skipForwardTarget(in: episode, at: time, duration: playbackManager.duration) else { return false }

        FileLog.shared.addMessage("Skipping forward to the end of the ad break at \(adEnd) from \(time) in \(episode.uuid)")
        playbackManager.seekTo(time: adEnd)
        StatsManager.shared.addSkippedTime(adEnd - time)
        return true
    }

    // MARK: - Zapping

    /// Whether a zap is of something at the very start or end of the episode, like an ident or the credits, which gets a
    /// short sound. Within a second, since the file and the feed can disagree slightly about how long the episode is.
    static func isAtEpisodeEdge(skipFrom start: TimeInterval, to end: TimeInterval, duration: TimeInterval) -> Bool {
        start < 1 || (duration > 0 && end > duration - 1)
    }

    /// Skips past an ad found in the downloaded file, offering to undo it
    private func checkForAdSkip() {
        adSkipCheck?.cancel()
        adSkipCheck = nil

        let playbackManager = playbackManager
        guard playbackManager.isPlaying, !playbackManager.isSeeking, let episode = playbackManager.currentEpisode else { return }

        let time = playbackManager.currentTime
        guard let skip = AdSkippingManager.shared.adSkip(in: episode, at: time) else {
            scheduleAdSkipCheck(for: episode, after: time)
            return
        }

        let episodeDuration = playbackManager.duration
        let skipTo = episodeDuration > 0 ? min(skip.end, episodeDuration) : skip.end
        FileLog.shared.addMessage("Skipping \(skip.spans.count) ads (\(skip.spans.map(\.kind.rawValue).joined(separator: ", "))) from \(time) to \(skipTo) in \(episode.uuid)")
        StatsManager.shared.addAutoSkipTime(skipTo - time)
        AdZapStats.shared.addZap(from: time, to: skipTo, in: episode.uuid)
        playbackManager.seekTo(time: skipTo)
        AdZapSoundPlayer.shared.play(short: Self.isAtEpisodeEdge(skipFrom: skip.start, to: skipTo, duration: episodeDuration))

        let episodeUuid = episode.uuid
        let title = skip.spans.count == 1 ? L10n.adSkippingSkipped : L10n.adSkippingSkippedPlural(skip.spans.count.localized())
        Task { @MainActor in
            Toast.show(title, actions: [.init(title: L10n.adSkippingUndo) {
                AdSkippingManager.shared.restore(skip.spans, in: episodeUuid)
                AdZapStats.shared.removeZaps(of: skip.spans, in: episodeUuid)
                guard playbackManager.currentEpisode?.uuid == episodeUuid else { return }
                playbackManager.seekTo(time: time)
            }])
        }
    }

    /// The progress tick only comes once a second, so check again exactly when an ad that's about to start begins
    private func scheduleAdSkipCheck(for episode: BaseEpisode, after time: TimeInterval) {
        let rate = max(playbackManager.effects.playbackSpeed, 0.1)
        guard let start = AdSkippingManager.shared.nextAdStart(in: episode, after: time, within: (Self.progressTickInterval + 0.5) * rate) else { return }

        let delay = (start - time) / rate
        let check = DispatchWorkItem { [weak self] in
            self?.checkForAdSkip()
        }
        adSkipCheck = check
        // A moment after the start, so the player is definitely inside the ad
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.05, execute: check)
    }
}
