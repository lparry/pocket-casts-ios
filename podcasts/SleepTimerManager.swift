import Foundation
import PocketCastsUtils
import AVFoundation
import AVKit

protocol SleepTimerPlayback {
    var isSleepTimerActive: Bool { get }
    func setSleepTimerInterval(_ stopIn: TimeInterval, automatic: Bool)
    func setSleepTimerEpisodeCount(_ count: Int)
    func cancelSleepTimer(userInitiated: Bool)
}

class SleepTimerManager {
    private let restartSleepTimerIfPlayingAgainWithin: TimeInterval = 5.minutes

    private let backgroundShakeObserver: BackgroundShakeObserver
    private let preferences: Preferences
    private let playback: () -> SleepTimerPlayback
    private let now: () -> Date
    private let calendar: () -> Calendar

    /// When playback was paused with a sleep timer still running, so a long pause can reset it
    private var pausedWithTimerAt: Date?

    private lazy var tonePlayer: AVAudioPlayer? = {
        guard let url = Bundle.main.url(forResource: "sleep-timer-restarted-sound", withExtension: "mp3") else {
            FileLog.shared.addMessage("[Sleep Timer] Unable to create tone player because the sound file is missing from the bundle.")
            return nil
        }

        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            return player
        } catch {
            FileLog.shared.addMessage("[Sleep Timer] Unable to create tone player because of an exception: \(error)")
            return nil
        }
    }()

    let sleepTimerFadeDuration = 5.seconds

    private lazy var fadeOutManager = FadeOutManager()

    init(backgroundShakeObserver: BackgroundShakeObserver = BackgroundShakeObserver(),
         preferences: Preferences = Preferences(),
         playback: @escaping () -> SleepTimerPlayback = { PlaybackManager.shared },
         now: @escaping () -> Date = { .now },
         calendar: @escaping () -> Calendar = { .autoupdatingCurrent }) {
        self.backgroundShakeObserver = backgroundShakeObserver
        self.preferences = preferences
        self.playback = playback
        self.now = now
        self.calendar = calendar
        backgroundShakeObserver.whenShook = { [weak self] in
            self?.restartSleepTimerAndPlayTone()
        }
    }

    func recordSleepTimerFinished(episodeUuid: String? = nil) {
        preferences.finishedDate = now()
        preferences.finishedEpisodeUuid = episodeUuid
        FileLog.shared.addMessage("Sleep Timer: finished (\(preferences.finishedDate?.description ?? ""))")
    }

    func recordRewind(episodeUuid: String) {
        if preferences.finishedEpisodeUuid == episodeUuid {
            preferences.finishedEpisodeUuid = nil
        }
    }

    func recordSleepTimerDuration(duration: TimeInterval?, onEpisodeEnd: Bool?, numberOfEpisodes: Int? = nil) {
        let setting = SleepTimerSetting(duration: duration, sleepOnEpisodeEnd: onEpisodeEnd, numberOfEpisodes: numberOfEpisodes)
        preferences.lastSetting = setting
        preferences.finishedEpisodeUuid = nil
        preferences.automaticTimerHeldUntil = nil
    }

    func cancelSleepTimer(userInitiated: Bool) {
        guard userInitiated else {
            return
        }

        preferences.finishedDate = .distantPast
        // Cancelling during the chosen hours means no timer tonight, so hold off until they end.
        if preferences.mode == .timeWindow {
            preferences.automaticTimerHeldUntil = preferences.timeWindow.end(ofWindowContaining: now(), calendar: calendar())
        }
    }

    /// Call when playback pauses
    func recordPause() {
        pausedWithTimerAt = playback().isSleepTimerActive ? now() : nil
    }

    /// A timer left running through a long pause is out of date by the time playback starts again. With a time of day
    /// timer, it starts again from the beginning inside the chosen hours, and stops outside them.
    private func resetTimerAfterLongPause() {
        defer { pausedWithTimerAt = nil }
        guard let pausedAt = pausedWithTimerAt, preferences.mode == .timeWindow, playback().isSleepTimerActive,
              now().timeIntervalSince(pausedAt) > restartSleepTimerIfPlayingAgainWithin else { return }

        playback().cancelSleepTimer(userInitiated: false)
        let currentDate = now()
        guard preferences.timeWindow.contains(currentDate, calendar: calendar()) else {
            FileLog.shared.addMessage("Sleep Timer: stopped after a long pause outside the chosen hours")
            return
        }

        FileLog.shared.addMessage("Sleep Timer: starting again after a long pause")
        activate(setting: preferences.lastSetting ?? preferences.automaticTimer, mode: .timeWindow)
    }

    func restartSleepTimerIfNeeded(episodeUuid: String? = nil) {
        resetTimerAfterLongPause()
        guard !playback().isSleepTimerActive else { return }

        let currentDate = now()
        let setting: SleepTimerSetting
        switch preferences.mode {
        case .off:
            return
        case .afterTimerEnds:
            guard let lastSetting = preferences.lastSetting, let finishedDate = preferences.finishedDate else { return }
            let elapsed = currentDate.timeIntervalSince(finishedDate)
            guard elapsed >= 0, elapsed <= restartSleepTimerIfPlayingAgainWithin else { return }
            setting = lastSetting
        case .timeWindow:
            guard preferences.timeWindow.contains(currentDate, calendar: calendar()) else { return }
            if let heldUntil = preferences.automaticTimerHeldUntil, currentDate < heldUntil { return }
            setting = preferences.automaticTimer
        }

        // Leave the finished episode available to rewind. Re-arming its episode timer here
        // would pause at the same ending again before the queue can advance.
        if setting.sleepOnEpisodeEnd == true, let episodeUuid, episodeUuid == preferences.finishedEpisodeUuid {
            return
        }

        activate(setting: setting, mode: preferences.mode)
    }

    func restartSleepTimer() {
        if let setting = preferences.lastSetting {
            if let duration = setting.duration {
                playback().setSleepTimerInterval(duration, automatic: false)
                Analytics.track(.playerSleepTimerRestarted, properties: ["time": duration, "reason": "device_shake"])
                FileLog.shared.addMessage("Sleep Timer: restarting it after device shake")
            }
        }
    }

    func performFadeOut(player: PlaybackProtocol) {
        fadeOutManager.player = player
        fadeOutManager.fadeOut(duration: sleepTimerFadeDuration)
    }

    private func activate(setting: SleepTimerSetting, mode: AutomaticMode) {
        // A time of day timer is a new timer rather than a restart of the last one.
        let event: AnalyticsEvent = mode == .timeWindow ? .playerSleepTimerAutomaticallyEnabled : .playerSleepTimerRestarted
        if let duration = setting.duration, duration.isFinite, duration > 0 {
            playback().setSleepTimerInterval(duration, automatic: true)
            Analytics.track(event, properties: ["time": duration])
        } else if setting.sleepOnEpisodeEnd == true, setting.duration == nil {
            let count = setting.numberOfEpisodes ?? preferences.numberOfEpisodes
            guard count > 0 else { return }
            playback().setSleepTimerEpisodeCount(count)
            Analytics.track(event, properties: ["time": "end_of_episode", "number_of_episodes": count])
        } else {
            return
        }
        FileLog.shared.addMessage("Sleep Timer: starting automatically (\(mode))")
    }

    private func restartSleepTimerAndPlayTone() {
        guard PlaybackManager.shared.isSleepTimerActive && Settings.shakeToRestartSleepTimer else {
            backgroundShakeObserver.stopObserving()
            return
        }

        restartSleepTimer()
        playTone()
    }

    func playTone() {
        guard let tonePlayer else { return }

        tonePlayer.play()
    }

    struct SleepTimerSetting: JSONEncodable, JSONDecodable {
        let duration: TimeInterval?
        let sleepOnEpisodeEnd: Bool?
        var numberOfEpisodes: Int? = nil

        static let defaultAutomaticDuration: TimeInterval = 10.minutes
        static let defaultAutomaticTimer = SleepTimerSetting(duration: defaultAutomaticDuration, sleepOnEpisodeEnd: nil)
    }

    /// The raw values are persisted, so keep them when adding or reordering cases.
    enum AutomaticMode: Int, CaseIterable, AnalyticsDescribable {
        case off = 0
        case afterTimerEnds = 1
        case timeWindow = 2

        var analyticsDescription: String {
            switch self {
            case .off: return "off"
            case .afterTimerEnds: return "after_timer_ends"
            case .timeWindow: return "time_of_day"
            }
        }
    }

    struct TimeWindow: JSONEncodable, JSONDecodable, Equatable {
        var startMinute: Int
        var endMinute: Int

        static let defaultWindow = TimeWindow(startMinute: 22 * 60, endMinute: 7 * 60)

        var isValid: Bool {
            (0..<1440).contains(startMinute) && (0..<1440).contains(endMinute) && startMinute != endMinute
        }

        func contains(_ date: Date, calendar: Calendar) -> Bool {
            guard isValid else { return false }
            let components = calendar.dateComponents([.hour, .minute], from: date)
            guard let hour = components.hour, let minute = components.minute else { return false }
            let currentMinute = hour * 60 + minute
            if startMinute < endMinute {
                return currentMinute >= startMinute && currentMinute < endMinute
            }
            return currentMinute >= startMinute || currentMinute < endMinute
        }

        /// When the window that `date` falls in closes, or nil when `date` is outside the window.
        func end(ofWindowContaining date: Date, calendar: Calendar) -> Date? {
            guard contains(date, calendar: calendar) else { return nil }
            return calendar.nextDate(after: date, matching: DateComponents(hour: endMinute / 60, minute: endMinute % 60), matchingPolicy: .nextTime)
        }
    }

    struct Preferences {
        let userDefaults: UserDefaults

        init(userDefaults: UserDefaults = .standard) {
            self.userDefaults = userDefaults
        }

        var mode: AutomaticMode {
            get {
                if let rawValue = userDefaults.object(forKey: Constants.UserDefaults.automaticSleepTimerMode) as? Int,
                   let mode = AutomaticMode(rawValue: rawValue) {
                    // Without the feature, a saved Time of Day choice keeps the restart switch on.
                    if mode == .timeWindow, !FeatureFlag.sleepTimerTimeOfDay.enabled {
                        return .afterTimerEnds
                    }
                    return mode
                }
                let legacyEnabled = userDefaults.object(forKey: Constants.UserDefaults.autoRestartSleepTimer) as? Bool ?? true
                return legacyEnabled ? .afterTimerEnds : .off
            }
            nonmutating set {
                userDefaults.set(newValue.rawValue, forKey: Constants.UserDefaults.automaticSleepTimerMode)
            }
        }

        var timeWindow: TimeWindow {
            get {
                (try? userDefaults.jsonObject(TimeWindow.self, forKey: Constants.UserDefaults.sleepTimerTimeWindow)) ?? .defaultWindow
            }
            nonmutating set {
                guard newValue.isValid else { return }
                userDefaults.setJSONObject(newValue, forKey: Constants.UserDefaults.sleepTimerTimeWindow)
            }
        }

        var lastSetting: SleepTimerSetting? {
            get {
                try? userDefaults.jsonObject(SleepTimerSetting.self, forKey: Constants.UserDefaults.sleepTimerSetting)
            }
            nonmutating set {
                userDefaults.setJSONObject(newValue, forKey: Constants.UserDefaults.sleepTimerSetting)
            }
        }

        /// The timer started by the time of day mode, chosen in the automatic sleep timer settings.
        var automaticTimer: SleepTimerSetting {
            get {
                (try? userDefaults.jsonObject(SleepTimerSetting.self, forKey: Constants.UserDefaults.automaticSleepTimerSetting)) ?? .defaultAutomaticTimer
            }
            nonmutating set {
                userDefaults.setJSONObject(newValue, forKey: Constants.UserDefaults.automaticSleepTimerSetting)
            }
        }

        var finishedDate: Date? {
            get { userDefaults.object(forKey: Constants.UserDefaults.sleepTimerFinishedDate) as? Date }
            nonmutating set { userDefaults.set(newValue, forKey: Constants.UserDefaults.sleepTimerFinishedDate) }
        }

        var finishedEpisodeUuid: String? {
            get { userDefaults.string(forKey: Constants.UserDefaults.sleepTimerFinishedEpisodeUuid) }
            nonmutating set { userDefaults.set(newValue, forKey: Constants.UserDefaults.sleepTimerFinishedEpisodeUuid) }
        }

        /// When automatic timers are held off after the listener cancelled one during the chosen hours.
        var automaticTimerHeldUntil: Date? {
            get { userDefaults.object(forKey: Constants.UserDefaults.automaticSleepTimerHeldUntil) as? Date }
            nonmutating set { userDefaults.set(newValue, forKey: Constants.UserDefaults.automaticSleepTimerHeldUntil) }
        }

        /// The number of episodes chosen for an end of episode timer in the player.
        var numberOfEpisodes: Int {
            get { userDefaults.object(forKey: Constants.UserDefaults.sleepTimerNumberOfEpisodes) as? Int ?? 1 }
            nonmutating set { userDefaults.set(newValue, forKey: Constants.UserDefaults.sleepTimerNumberOfEpisodes) }
        }
    }
}
