import Foundation

class FadeOutManager {
    weak var player: PlaybackProtocol?

    private var timer: Timer?

    private let volumeChangesPerSecond = 30.0
    private var currentChange = 0.0
    private var fadeDuration = 5.0
    private let fadeVelocity = 2.0
    private let fromVolume = 1.0
    private let toVolume = 0.0
    private var totalNumberOfVolumeChanges = 0.0
    private lazy var timerDelay = 1.0 / volumeChangesPerSecond


    /// Performs a fade out on the given `PlaybackProtocol` by using a logarithmic algorithm
    /// This way the final results is smooth 🧈 to the human's hearing 👂
    /// - Parameter duration: the duration of the fade out effect
    func fadeOut(duration: TimeInterval) {
        fadeDuration = duration
        currentChange = 0
        totalNumberOfVolumeChanges = fadeDuration * volumeChangesPerSecond
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(timerDelay), repeats: true) { [weak self] _ in
            guard let self,
                  currentChange < totalNumberOfVolumeChanges else {
                self?.timer?.invalidate()
                return
            }

            let normalizedTime = (currentChange / totalNumberOfVolumeChanges).betweenZeroAndOne
            let volumeMultiplier = pow(M_E, -fadeVelocity * normalizedTime) * (1 - normalizedTime)
            let newVolume = toVolume - (toVolume - fromVolume) * volumeMultiplier

            player?.isPlaying == true ? player?.setVolume(Float(newVolume)) : timer?.invalidate()

            currentChange += 1
        }
    }
}

private extension Double {
    var betweenZeroAndOne: Double {
        max(0, min(1, self))
    }
}

/// The sleep timer fades the volume out before it pauses, so a few words get lost in the fade. This remembers where the
/// fade started, so playing again goes back there.
final class SleepTimerFadeOutRewind {
    static let shared = SleepTimerFadeOutRewind()

    struct Rewind: Equatable {
        let episodeUuid: String
        let fadeStartedAt: TimeInterval
        var pausedAt: TimeInterval?
    }

    private var rewind: Rewind?

    /// Call when the sleep timer starts fading out
    func fadeStarted(episodeUuid: String?, at position: TimeInterval) {
        rewind = episodeUuid.map { Rewind(episodeUuid: $0, fadeStartedAt: position) }
    }

    /// Call when the sleep timer pauses at the end of its fade
    func paused(episodeUuid: String?, at position: TimeInterval) {
        guard let episodeUuid, rewind?.episodeUuid == episodeUuid else { return }
        rewind?.pausedAt = position
    }

    /// Where to play from when playback resumes after the sleep timer faded it out and paused it, or nil to carry on as
    /// usual. Only the first play after it counts.
    func positionToResumeFrom(episodeUuid: String, position: TimeInterval) -> TimeInterval? {
        defer { rewind = nil }
        return Self.positionToResumeFrom(after: rewind, episodeUuid: episodeUuid, position: position)
    }

    static func positionToResumeFrom(after rewind: Rewind?, episodeUuid: String, position: TimeInterval) -> TimeInterval? {
        guard let rewind, let pausedAt = rewind.pausedAt, rewind.episodeUuid == episodeUuid,
              // Still where it paused, so the listener hasn't seeked or skipped since
              abs(position - pausedAt) <= 1,
              rewind.fadeStartedAt < position else { return nil }
        return rewind.fadeStartedAt
    }
}
