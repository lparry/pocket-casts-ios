import AVFoundation
import BackgroundTasks
import Combine
import Foundation
import os
import PocketCastsDataModel
import PocketCastsUtils
import UIKit

/// Finds the ads in downloaded episodes and tells playback which ones to skip.
///
/// Every downloaded episode is scanned once for each file it's downloaded as: when a download
/// finishes, and as a backfill whenever the app launches or comes to the foreground. Finding ads costs
/// money, so it waits until an episode is playing or near the top of Up Next (see `upNextLimit`), and
/// transcribing costs battery, so downloads further down are only transcribed while charging. A background
/// processing task carries on with the queue while the device is charging. The local file is
/// transcribed on device and the timestamped transcript goes to an `AdClassifier`: OpenRouter, with
/// the listener's own key, falling back to Apple's on-device model only if OpenRouter's answer can't be used.
/// When OpenRouter can't be reached the scan fails and is tried again later. Nothing is scanned without a key. The resulting spans are in the timeline of that download, so they're only used
/// while it's still the file on disk.
///
/// Processing runs on the main actor, but playback reads spans from the progress tick, so that state is behind a lock.
final class AdSkippingManager: ObservableObject, @unchecked Sendable {
    static let shared = AdSkippingManager()

    static let backgroundTaskIdentifier = "au.com.shiftyjelly.podcasts.AdSkipping"

    enum Status: Equatable {
        case queued
        /// `progress` runs from 0 to 1, once the first part of the transcript is in
        case transcribing(progress: Double?, timeLeft: TimeInterval?)
        case classifying
        case finished(adCount: Int, classifier: String)
        case failed(String)
        /// Transcribed, but not near enough the top of Up Next to pay for finding its ads yet
        case waitingForUpNext
        /// Not transcribed, and the phone isn't charging, or is too hot or in Low Power Mode
        case waitingForPower
    }

    /// What a scan of one download should do now
    enum ScanPlan: Equatable {
        /// Transcribe if needed, then find the ads
        case full
        /// Transcribe ahead of time, and find the ads once it's near the top of Up Next
        case transcribeOnly
        case waitingForUpNext
        case waitingForPower
    }

    /// The state of the phone that decides when transcribing is worth the battery
    struct ScanConditions: Equatable {
        var isCharging: Bool
        var isLowPowerMode: Bool
        /// The thermal state is serious or critical
        var isHot: Bool
    }

    /// The status of each episode queued since launch
    @MainActor
    @Published private(set) var statuses: [String: Status] = [:]

    /// Bumped whenever a stored analysis changes, so the settings screen can reload
    @MainActor
    @Published private(set) var analysesVersion = 0

    /// Bumped whenever an episode's scan hits an error, so its Ad Zapping section shows it
    @MainActor
    @Published private(set) var errorsVersion = 0

    let store: AdSpanStore
    private let transcriptStore: TranscriptStore
    private let failureStore: AdScanFailureStore
    private let errorLog: AdScanErrorLog
    private let retention: AdDataRetention

    private let transcriberProvider: () -> EpisodeTranscriber?
    private let classifiersProvider: (_ openRouterApiKey: String?, _ openRouterModel: String) -> [AdClassifier]
    private let dataManager: DataManager

    /// The two halves of a scan, which run side by side, so one episode can be transcribed while another's ads are found
    enum Stage: CaseIterable {
        /// On device, costing battery
        case transcription
        /// Finding the ads in a transcript, costing money, and placing their edges
        case detection

        /// How many episodes the stage works on at once. Finding ads mostly waits on OpenRouter, so a few go at a time.
        /// Transcribing is heavy, so it's one at a time, and so is the on-device model, which takes turns with it.
        var slots: Int {
            switch self {
            case .transcription:
                1
            case .detection:
                3
            }
        }
    }

    /// What should happen next to an episode that isn't scanned yet
    enum ScanStep: Equatable {
        case transcribe
        case findAds
        case wait(Status)
        /// Transcribed, and its podcast doesn't have its ads found, so there's nothing left to do
        case done
    }

    /// The episodes waiting for each stage, in the order they'll be done
    @MainActor
    private var queues: [Stage: [String]] = [.transcription: [], .detection: []]
    /// The episodes each stage is working on, and the work for each
    @MainActor
    private var running: [Stage: [String: Task<Void, Never>]] = [:]
    @MainActor
    private var working: Set<String> {
        Set(running.values.flatMap(\.keys))
    }
    /// Episodes re-downloaded or rescanned while they were being worked on, which are scanned again when that's done
    @MainActor
    private var rescanWhenDone: Set<String> = []
    /// How long each transcript made this session took, kept for the analysis made from it
    @MainActor
    private var transcriptionTimes: [String: TimeInterval] = [:]
    /// Early scans of the first few minutes of the episodes being transcribed. See `EarlyAdScan`.
    @MainActor
    private var earlyScans: [String: Task<Void, Never>] = [:]
    /// Transcribing and the on-device model are both heavy, so they take turns
    @MainActor
    private let onDeviceWork = OnDeviceWorkGate()
    /// Keeps a scan going for a while after the app is backgrounded
    @MainActor
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    /// Episodes that failed for a reason that may clear up, like no network, so they're tried again on the next foreground
    @MainActor
    private var retryableFailures: Set<String> = []
    @MainActor
    private var idleContinuations: [CheckedContinuation<Void, Never>] = []
    /// Set when a background task runs out of time with nothing playing, so nothing new starts until the app is next active
    /// or playback starts
    @MainActor
    private var isPaused = false
    /// Set when the background time runs out while audio is playing. Playing keeps the app running, so work carries on
    /// without asking for more time until the app is next active or playback starts again.
    @MainActor
    private var backgroundTimeUsedUp = false
    /// Episodes the listener asked to scan, which ignore the Up Next and battery limits
    @MainActor
    private var requested: Set<String> = []
    /// Waits for Up Next or the power state to settle before looking for what to scan
    @MainActor
    private var rescanTask: Task<Void, Never>?

    private struct PlaybackState {
        /// Spans the listener chose to hear with Undo, keyed by episode, so they aren't skipped again this session
        var restoredSpans: [String: Set<AdSpan>] = [:]

        /// An ad the listener asked to hear from the Ad Scanning screen, keyed by episode, which plays through once
        var previewedSpans: [String: AdSpan] = [:]

        /// Whether each episode's stored analysis was made from the file that's on disk now
        var analysisMatchesFile: [String: Bool] = [:]

        /// The kinds of ad the listener wants skipped
        var skippedKinds: Set<AdSpan.Kind> = AdSkippingManager.loadSkippedKinds()

        /// Whether Ad Zapping is switched on at all
        var isEnabled: Bool = UserDefaults.standard.object(forKey: AdSkippingManager.enabledDefaultsKey) as? Bool ?? true

        /// Podcasts the listener knows are ad free, so their ads are never found or skipped
        var unscannedPodcasts: Set<String> = Set(UserDefaults.standard.stringArray(forKey: AdSkippingManager.unscannedPodcastsDefaultsKey) ?? [])

        /// Podcasts that aren't transcribed either, so nothing is done with them at all
        var untranscribedPodcasts: Set<String> = AdSkippingManager.loadUntranscribedPodcasts()
    }

    private let playbackState = OSAllocatedUnfairLock(initialState: PlaybackState())

    init(store: AdSpanStore = AdSpanStore(),
         transcriptStore: TranscriptStore = TranscriptStore(),
         failureStore: AdScanFailureStore = AdScanFailureStore(),
         errorLog: AdScanErrorLog = AdScanErrorLog(),
         retention: AdDataRetention = AdDataRetention(),
         dataManager: DataManager = .shared,
         transcriberProvider: (() -> EpisodeTranscriber?)? = nil,
         classifiersProvider: ((_ openRouterApiKey: String?, _ openRouterModel: String) -> [AdClassifier])? = nil) {
        self.store = store
        self.transcriptStore = transcriptStore
        self.failureStore = failureStore
        self.errorLog = errorLog
        self.retention = retention
        self.dataManager = dataManager
        self.transcriberProvider = transcriberProvider ?? {
            if #available(iOS 26, *) {
                return SpeechAnalyzerTranscriber()
            }
            return nil
        }
        self.classifiersProvider = classifiersProvider ?? Self.defaultClassifiers
    }

    /// Call while the app is finishing launching, so the background task is registered in time
    @MainActor
    func setup() {
        NotificationCenter.default.addObserver(self, selector: #selector(episodeDownloaded(_:)), name: Constants.Notifications.episodeDownloaded, object: nil)
        for name in [Constants.Notifications.episodeDownloadStatusChanged, Constants.Notifications.episodeArchiveStatusChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(downloadStatusChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(playbackStarted), name: Constants.Notifications.playbackStarted, object: nil)

        // What's near the top of Up Next and whether the phone is charging decide what's scanned
        UIDevice.current.isBatteryMonitoringEnabled = true
        for name in [Constants.Notifications.upNextQueueChanged, Constants.Notifications.playbackTrackChanged, UIDevice.batteryStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(scanConditionsChanged), name: name, object: nil)
        }

        let transcriptStore = transcriptStore
        Task.detached(priority: .utility) {
            transcriptStore.migrateLegacyFiles()
        }

        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.backgroundTaskIdentifier, using: .main) { [weak self] task in
            guard let self, let task = task as? BGProcessingTask else { return }
            MainActor.assumeIsolated {
                self.handleBackgroundTask(task)
            }
        }
    }

    // MARK: - OpenRouter

    private static let apiKeyKeychainKey = "AdSkippingOpenRouterApiKey"
    private static let modelDefaultsKey = "AdSkippingOpenRouterModel"

    @MainActor
    var openRouterApiKey: String? {
        get {
            (try? KeychainHelper.string(for: Self.apiKeyKeychainKey))?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmptyString
        }
        set {
            if let newValue = newValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmptyString {
                KeychainHelper.save(string: newValue, key: Self.apiKeyKeychainKey, accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
            } else {
                KeychainHelper.removeKey(Self.apiKeyKeychainKey)
            }
            objectWillChange.send()
            classifiersChanged()
        }
    }

    /// The OpenRouter model slug, like `anthropic/claude-sonnet-5.5`
    @MainActor
    var openRouterModel: String {
        get {
            UserDefaults.standard.string(forKey: Self.modelDefaultsKey)?.nilIfEmptyString ?? OpenRouterAdClassifier.defaultModel
        }
        set {
            let model = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard model != openRouterModel else { return }

            UserDefaults.standard.set(model.isEmpty ? nil : model, forKey: Self.modelDefaultsKey)
            objectWillChange.send()
            classifiersChanged()
        }
    }

    /// The classifiers to try, in order
    @MainActor
    var classifiers: [AdClassifier] {
        classifiersProvider(openRouterApiKey, openRouterModel)
    }

    /// OpenRouter finds the ads. The on-device model is too unreliable to use on its own, so it's only a backup for
    /// when OpenRouter's answer can't be used, and nothing is scanned without a key.
    private static func defaultClassifiers(openRouterApiKey: String?, openRouterModel: String) -> [AdClassifier] {
        guard let openRouterApiKey else { return [] }

        var classifiers: [AdClassifier] = [OpenRouterAdClassifier(apiKey: openRouterApiKey, model: openRouterModel)]
        if #available(iOS 26, *), FoundationModelsAdClassifier.isAvailable {
            classifiers.append(FoundationModelsAdClassifier())
        }
        return classifiers
    }

    /// Identifies a set of classifiers, so a failure is only remembered until the model or key changes
    static func classifiersKey(_ classifiers: [AdClassifier]) -> String {
        classifiers.map(\.identifier).joined(separator: ",")
    }

    /// Episodes that failed may work with different classifiers, so give them another go
    @MainActor
    private func classifiersChanged() {
        statuses = statuses.filter { _, status in
            if case .failed = status { return false }
            return true
        }
        retryableFailures.removeAll()
        scanMissing()
    }

    // MARK: - Limits

    private static let upNextLimitDefaultsKey = "AdSkippingUpNextLimit"
    static let defaultUpNextLimit = 3
    static let upNextLimitOptions = [1, 3, 5, 10]

    /// How many episodes at the top of Up Next have their ads found, as well as the one playing, or nil for every download.
    /// Downloads outside it are only transcribed, and only while charging, so a long list of downloads costs nothing.
    @MainActor
    var upNextLimit: Int? {
        get {
            guard let limit = UserDefaults.standard.object(forKey: Self.upNextLimitDefaultsKey) as? Int else { return Self.defaultUpNextLimit }
            return limit > 0 ? limit : nil
        }
        set {
            UserDefaults.standard.set(newValue ?? 0, forKey: Self.upNextLimitDefaultsKey)
            objectWillChange.send()
            scanMissing()
        }
    }

    /// The episodes whose ads are found automatically: the one playing and the first `limit` of Up Next, or nil for all
    static func detectionWindow(nowPlaying: String?, upNext: [String], limit: Int?) -> Set<String>? {
        guard let limit else { return nil }
        return Set([nowPlaying].compactMap { $0 } + upNext.prefix(limit))
    }

    /// Finding ads costs money, so it only happens in the detection window. Transcribing costs battery, so it happens for any
    /// download while charging, but on battery only for the window, and never when the phone is hot or in Low Power Mode.
    /// A scan the listener asked for ignores all of this, and so does the episode playing and the one up next, since the
    /// listener is about to hear their ads. See `imminentEpisodes`.
    static func scanPlan(requested: Bool, inDetectionWindow: Bool, hasTranscript: Bool, conditions: ScanConditions) -> ScanPlan {
        if requested {
            return .full
        }

        let canTranscribe = !conditions.isHot && (conditions.isCharging || (inDetectionWindow && !conditions.isLowPowerMode))
        if inDetectionWindow {
            return hasTranscript || canTranscribe ? .full : .waitingForPower
        }
        if hasTranscript {
            return .waitingForUpNext
        }
        return canTranscribe ? .transcribeOnly : .waitingForPower
    }

    /// Which stage a scan goes to next. A download that's already transcribed goes straight to finding its ads, unless its
    /// podcast is only transcribed, when it's done.
    static func nextStep(plan: ScanPlan, hasTranscript: Bool, findsAds: Bool = true) -> ScanStep {
        if !findsAds {
            switch plan {
            case .waitingForPower:
                return .wait(.waitingForPower)
            default:
                return hasTranscript ? .done : .transcribe
            }
        }

        switch plan {
        case .full:
            return hasTranscript ? .findAds : .transcribe
        case .transcribeOnly:
            return hasTranscript ? .wait(.waitingForUpNext) : .transcribe
        case .waitingForUpNext:
            return .wait(.waitingForUpNext)
        case .waitingForPower:
            return .wait(.waitingForPower)
        }
    }

    @MainActor
    private func nextStep(for episode: BaseEpisode, window: Set<String>?, imminent: Set<String>, conditions: ScanConditions) -> ScanStep {
        let hasTranscript = transcriptStore.hasTranscript(for: episode.uuid, audioFileSize: Self.fileSize(of: episode))
        let plan = Self.scanPlan(requested: requested.contains(episode.uuid) || imminent.contains(episode.uuid), inDetectionWindow: window?.contains(episode.uuid) ?? true, hasTranscript: hasTranscript, conditions: conditions)
        return Self.nextStep(plan: plan, hasTranscript: hasTranscript, findsAds: isFindingAds(episode))
    }

    @MainActor
    private func nextStep(for uuid: String) -> ScanStep? {
        dataManager.findBaseEpisode(uuid: uuid).map { nextStep(for: $0, window: currentDetectionWindow(), imminent: imminentEpisodes(), conditions: Self.currentConditions()) }
    }

    @MainActor
    static func currentConditions() -> ScanConditions {
        let batteryState = UIDevice.current.batteryState
        return ScanConditions(isCharging: batteryState == .charging || batteryState == .full,
                              isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                              isHot: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)
    }

    @MainActor
    private func currentDetectionWindow() -> Set<String>? {
        guard let limit = upNextLimit else { return nil }

        let (nowPlaying, upNext) = currentUpNext()
        return Self.detectionWindow(nowPlaying: nowPlaying, upNext: upNext, limit: limit)
    }

    @MainActor
    private func imminentEpisodes() -> Set<String> {
        let (nowPlaying, upNext) = currentUpNext()
        return Self.imminentEpisodes(nowPlaying: nowPlaying, upNext: upNext)
    }

    /// The episode playing and the next one up, or the first two up when nothing is playing
    static func imminentEpisodes(nowPlaying: String?, upNext: [String]) -> Set<String> {
        Set(upNextOrder(nowPlaying: nowPlaying, upNext: Array(upNext.prefix(2))).prefix(2))
    }

    /// The playing episode and Up Next after it, in queue order. Scanning, the detection window and the Ad Zapping list
    /// all go by this, so they can't disagree.
    @MainActor
    private func currentUpNext() -> (nowPlaying: String?, upNext: [String]) {
        let playbackManager = PlaybackManager.shared
        return (playbackManager.currentEpisode?.uuid, playbackManager.queue.allEpisodes(includeNowPlaying: false).map(\.uuid))
    }

    /// The playing episode first, then the rest of Up Next in its order
    static func upNextOrder(nowPlaying: String?, upNext: [String]) -> [String] {
        var seen = Set<String>()
        return ([nowPlaying].compactMap { $0 } + upNext).filter { seen.insert($0).inserted }
    }

    /// Up Next, charging, Low Power Mode and the thermal state can all change often, and from any thread
    @objc private func scanConditionsChanged() {
        Task { @MainActor in
            self.rescanTask?.cancel()
            self.rescanTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }

                self.stopTranscribingIfNoLongerAllowed()
                self.scanMissing()
            }
        }
    }

    /// Stops transcribing ahead of time when the phone comes off the charger, so the battery isn't used for it
    @MainActor
    private func stopTranscribingIfNoLongerAllowed() {
        for (uuid, task) in running[.transcription] ?? [:] {
            guard case .wait = nextStep(for: uuid) else { continue }

            let conditions = Self.currentConditions()
            FileLog.shared.addMessage("AdSkipping: stopped transcribing \(uuid) (charging: \(conditions.isCharging), Low Power Mode: \(conditions.isLowPowerMode), hot: \(conditions.isHot))")
            task.cancel()
        }
    }

    // MARK: - Kinds

    private static let skippedKindsDefaultsKey = "AdSkippingSkippedKinds"

    /// Every kind is skipped until the listener turns one off. Spans keep their kind, so changing this needs no rescan.
    var skippedKinds: Set<AdSpan.Kind> {
        playbackState.withLock { $0.skippedKinds }
    }

    @MainActor
    func setSkipping(_ kind: AdSpan.Kind, _ skip: Bool) {
        let kinds = playbackState.withLock { state in
            if skip {
                state.skippedKinds.insert(kind)
            } else {
                state.skippedKinds.remove(kind)
            }
            return state.skippedKinds
        }
        UserDefaults.standard.set(kinds.map(\.rawValue).sorted(), forKey: Self.skippedKindsDefaultsKey)
        UserDefaults.standard.set(AdSpan.Kind.allCases.map(\.rawValue), forKey: Self.knownKindsDefaultsKey)
        objectWillChange.send()
    }

    /// The kinds there were when the listener last chose which to skip, so a kind added since is skipped like the rest
    private static let knownKindsDefaultsKey = "AdSkippingKnownKinds"
    /// The kinds there were before `knownKindsDefaultsKey` was saved
    private static let originalKinds: Set<AdSpan.Kind> = [.hostRead, .inserted, .crossPromo, .selfPromo]

    static func loadSkippedKinds(from defaults: UserDefaults = .standard) -> Set<AdSpan.Kind> {
        guard let rawValues = defaults.stringArray(forKey: skippedKindsDefaultsKey) else {
            return Set(AdSpan.Kind.allCases)
        }

        let known = defaults.stringArray(forKey: knownKindsDefaultsKey).map { Set($0.compactMap(AdSpan.Kind.init(rawValue:))) } ?? originalKinds
        let newKinds = Set(AdSpan.Kind.allCases).subtracting(known)
        return Set(rawValues.compactMap(AdSpan.Kind.init(rawValue:))).union(newKinds)
    }

    // MARK: - On and Off

    private static let enabledDefaultsKey = "AdSkippingEnabled"

    /// Off, nothing is transcribed, scanned or zapped, and every episode is treated like one whose podcast isn't scanned.
    /// The key, transcripts and scans are all kept, so turning it back on carries on from where it was.
    var isEnabled: Bool {
        playbackState.withLock { $0.isEnabled }
    }

    @MainActor
    func setEnabled(_ enabled: Bool) {
        playbackState.withLock { $0.isEnabled = enabled }
        UserDefaults.standard.set(enabled, forKey: Self.enabledDefaultsKey)
        objectWillChange.send()

        if enabled {
            scanMissing()
        } else {
            for stage in Stage.allCases {
                queues[stage] = []
            }
            requested = []
            rescanWhenDone = []
            statuses = [:]
            cancelWork()
            updateBackgroundTask()
        }
    }

    // MARK: - Podcasts

    // Each podcast has two switches: Transcribe Episodes, and Find Ads, which needs a transcript so is off while
    // transcribing is. Find Ads off is saved as being in `unscannedPodcasts`, and Transcribe off as being in
    // `untranscribedPodcasts`.
    private static let unscannedPodcastsDefaultsKey = "AdSkippingUnscannedPodcasts"
    private static let untranscribedPodcastsDefaultsKey = "AdSkippingUntranscribedPodcasts"

    /// There used to be one switch, Scan for Ads, saved as `unscannedPodcasts`, so a podcast that had it off starts with
    /// both off. The result is saved, so turning Find Ads off later doesn't turn transcribing off with it.
    static func loadUntranscribedPodcasts(from defaults: UserDefaults = .standard) -> Set<String> {
        if let saved = defaults.stringArray(forKey: untranscribedPodcastsDefaultsKey) {
            return Set(saved)
        }

        let migrated = defaults.stringArray(forKey: unscannedPodcastsDefaultsKey) ?? []
        defaults.set(migrated.sorted(), forKey: untranscribedPodcastsDefaultsKey)
        return Set(migrated)
    }

    func isTranscribing(podcastUuid: String) -> Bool {
        !playbackState.withLock { $0.untranscribedPodcasts.contains(podcastUuid) }
    }

    func isFindingAds(podcastUuid: String) -> Bool {
        playbackState.withLock { !$0.untranscribedPodcasts.contains(podcastUuid) && !$0.unscannedPodcasts.contains(podcastUuid) }
    }

    /// Whether this episode's podcast is transcribed. Files the listener uploaded always are, while Ad Zapping is on.
    func isTranscribing(_ episode: BaseEpisode) -> Bool {
        guard isEnabled else { return false }
        guard let episode = episode as? Episode else { return true }
        return isTranscribing(podcastUuid: episode.podcastUuid)
    }

    /// Whether ads are found and skipped in this episode's podcast. Files the listener uploaded always are, while Ad
    /// Zapping is on.
    func isFindingAds(_ episode: BaseEpisode) -> Bool {
        guard isEnabled else { return false }
        guard let episode = episode as? Episode else { return true }
        return isFindingAds(podcastUuid: episode.podcastUuid)
    }

    @MainActor
    func setTranscribing(_ transcribe: Bool, podcastUuid: String) {
        let podcasts = playbackState.withLock { state in
            if transcribe {
                state.untranscribedPodcasts.remove(podcastUuid)
            } else {
                state.untranscribedPodcasts.insert(podcastUuid)
            }
            return state.untranscribedPodcasts
        }
        UserDefaults.standard.set(podcasts.sorted(), forKey: Self.untranscribedPodcastsDefaultsKey)
        podcastSettingsChanged(podcastUuid)
    }

    @MainActor
    func setFindingAds(_ findAds: Bool, podcastUuid: String) {
        let podcasts = playbackState.withLock { state in
            if findAds {
                state.unscannedPodcasts.remove(podcastUuid)
            } else {
                state.unscannedPodcasts.insert(podcastUuid)
            }
            return state.unscannedPodcasts
        }
        UserDefaults.standard.set(podcasts.sorted(), forKey: Self.unscannedPodcastsDefaultsKey)
        podcastSettingsChanged(podcastUuid)
    }

    /// Takes the podcast's episodes out of the queues, then puts back what its switches still allow
    @MainActor
    private func podcastSettingsChanged(_ podcastUuid: String) {
        objectWillChange.send()

        let episodeUuids = Set((Array(queues.values.joined()) + statuses.filter { $0.value == .waitingForUpNext || $0.value == .waitingForPower }.keys).filter { uuid in
            dataManager.findEpisode(uuid: uuid)?.podcastUuid == podcastUuid
        })
        for stage in Stage.allCases {
            queues[stage]?.removeAll { episodeUuids.contains($0) }
        }
        for uuid in episodeUuids {
            statuses[uuid] = nil
        }
        scanMissing()
    }

    // MARK: - Playback

    /// Ads in the same break are joined into one skip when they're at most this far apart, so the jingles and pauses between them don't play
    static let breakGap: TimeInterval = 8

    /// Neighbouring ads are in the same break when they're close, or when nothing is said between them
    static func isSameBreak(_ previous: AdSpan, _ next: AdSpan, wordlessGaps: [WordlessGap] = []) -> Bool {
        next.start - previous.end <= breakGap || wordlessGaps.contains(WordlessGap(start: previous.end, end: next.start))
    }

    /// What to skip at `time`, if it's in an ad
    func adSkip(in episode: BaseEpisode, at time: TimeInterval) -> AdSkip? {
        guard let (spans, kinds, restored) = skippableSpans(in: episode, at: time) else { return nil }
        let wordlessGaps = currentAnalysis(for: episode)?.wordlessGaps ?? []
        return Self.adSkip(in: spans, at: time, skipping: kinds, restored: restored, wordlessGaps: wordlessGaps)
    }

    /// When the next ad starts, if it's after `time` and no more than `within` away
    func nextAdStart(in episode: BaseEpisode, after time: TimeInterval, within: TimeInterval) -> TimeInterval? {
        guard let (spans, kinds, restored) = skippableSpans(in: episode, at: time) else { return nil }
        return spans.first { $0.start > time && $0.start - time <= within && kinds.contains($0.kind) && !restored.contains($0) }?.start
    }

    private func skippableSpans(in episode: BaseEpisode, at time: TimeInterval) -> ([AdSpan], Set<AdSpan.Kind>, Set<AdSpan>)? {
        guard isFindingAds(episode), let analysis = currentAnalysis(for: episode), !analysis.isSuspect, !analysis.spans.isEmpty else {
            return nil
        }

        let (restored, skippedKinds) = playbackState.withLock { state in
            var restored = state.restoredSpans[episode.uuid] ?? []
            state.previewedSpans[episode.uuid] = Self.preview(state.previewedSpans[episode.uuid], at: time)
            if let previewed = state.previewedSpans[episode.uuid] {
                restored.insert(previewed)
            }
            return (restored, state.skippedKinds)
        }
        return (analysis.spans, skippedKinds, restored)
    }

    /// The previewed ad, until playback reaches its end, after which it's skipped like any other
    static func preview(_ span: AdSpan?, at time: TimeInterval) -> AdSpan? {
        guard let span, time < span.end else { return nil }
        return span
    }

    /// A wordless gap only joins two ads that are both being skipped, since it was found between neighbours, and an ad
    /// that's playing between them would have words in it
    static func adSkip(in spans: [AdSpan], at time: TimeInterval, skipping kinds: Set<AdSpan.Kind>, restored: Set<AdSpan>, wordlessGaps: [WordlessGap] = []) -> AdSkip? {
        let skippable = spans.filter { kinds.contains($0.kind) && !restored.contains($0) }.sorted { $0.start < $1.start }
        guard let index = skippable.firstIndex(where: { $0.contains(time) }) else { return nil }

        var joined = [skippable[index]]
        for span in skippable[(index + 1)...] {
            guard let last = joined.last, isSameBreak(last, span, wordlessGaps: wordlessGaps) else { break }
            joined.append(span)
        }

        let skip = AdSkip(spans: joined)
        // Don't bother skipping the last moment of an ad, though a short ident is mostly that
        return skip.end - time > min(1, (skip.end - skip.start) / 4) ? skip : nil
    }

    /// Where skipping forward should land when playback is in an ad that's playing rather than being zapped, because its
    /// kind is switched off or it was un-zapped: the end of its break, where the show resumes. Nil for the usual skip.
    func skipForwardTarget(in episode: BaseEpisode, at time: TimeInterval, duration: TimeInterval) -> TimeInterval? {
        guard isFindingAds(episode), let analysis = currentAnalysis(for: episode) else { return nil }

        let (restored, kinds) = playbackState.withLock { state in
            var restored = state.restoredSpans[episode.uuid] ?? []
            if let previewed = state.previewedSpans[episode.uuid] {
                restored.insert(previewed)
            }
            return (restored, state.skippedKinds)
        }
        return Self.skipForwardTarget(in: analysis, at: time, skipping: kinds, restored: restored, duration: duration)
    }

    /// Ads after the one playing join its break whatever their kind, so the skip lands where the show resumes.
    /// A suspect analysis may have the show marked as ads, so it's left alone.
    static func skipForwardTarget(in analysis: EpisodeAdAnalysis, at time: TimeInterval, skipping kinds: Set<AdSpan.Kind>, restored: Set<AdSpan>, duration: TimeInterval) -> TimeInterval? {
        guard !analysis.isSuspect else { return nil }

        let spans = analysis.spans.sorted { $0.start < $1.start }
        guard let index = spans.firstIndex(where: { $0.contains(time) && (!kinds.contains($0.kind) || restored.contains($0)) }) else { return nil }

        var last = spans[index]
        for span in spans[(index + 1)...] {
            guard isSameBreak(last, span, wordlessGaps: analysis.wordlessGaps ?? []) else { break }
            last = span
        }

        let end = duration > 0 ? min(last.end, duration) : last.end
        return end > time ? end : nil
    }

    /// How long after an ad ends a skip back over it still counts as wanting to hear it, and how long before the ad it can land
    static let unzapWindow: TimeInterval = 120

    /// Lets the ads a skip back lands in or jumps back over play, like Undo on the toast, since the listener is often
    /// using a car or headphones and never sees the toast. Returns the ads it un-zapped.
    @discardableResult
    func unzapAds(in episode: BaseEpisode, skippingBackFrom from: TimeInterval, to: TimeInterval) -> [AdSpan] {
        guard let (spans, kinds, restored) = skippableSpans(in: episode, at: to) else { return [] }

        let unzapped = Self.adsToUnzap(in: spans, from: from, to: to, skipping: kinds, restored: restored)
        if !unzapped.isEmpty {
            restore(unzapped, in: episode.uuid)
        }
        return unzapped
    }

    /// The ads that would be zapped which a skip back from `from` to `to` lands in or jumps back over. Only ads that ended
    /// within `window` of `from` and start within `window` of `to` count, so rewinding a long way to hear the show again
    /// doesn't un-zap the ads along the way.
    static func adsToUnzap(in spans: [AdSpan], from: TimeInterval, to: TimeInterval, skipping kinds: Set<AdSpan.Kind>, restored: Set<AdSpan>, window: TimeInterval = unzapWindow) -> [AdSpan] {
        guard to < from else { return [] }

        return spans.filter { span in
            kinds.contains(span.kind)
                && !restored.contains(span)
                // Behind where playback was, and ending after where it lands, so it's landed in or jumped over
                && span.start < from
                && span.end > to
                && from - span.end <= window
                && span.start - to <= window
        }
    }

    /// Stops these ads being skipped again until the next launch
    func restore(_ spans: [AdSpan], in episodeUuid: String) {
        playbackState.withLock { $0.restoredSpans[episodeUuid, default: []].formUnion(spans) }
    }

    /// The analysis to show for an episode: the one for the download on disk, or for one that was archived or deleted
    /// within the last day. Only `currentAnalysis` is used for zapping.
    func viewableAnalysis(for episode: BaseEpisode, now: Date = Date()) -> EpisodeAdAnalysis? {
        guard !episode.downloaded(pathFinder: DownloadManager.shared) else { return currentAnalysis(for: episode) }
        guard retention.isKept(episode.uuid, now: now) else { return nil }
        return store.analysis(for: episode.uuid)
    }

    /// The stored analysis, if it was made from the download that's on disk now. Spans never line up with a stream.
    func currentAnalysis(for episode: BaseEpisode) -> EpisodeAdAnalysis? {
        guard var analysis = store.analysis(for: episode.uuid), episode.downloaded(pathFinder: DownloadManager.shared) else { return nil }

        let rejudged = analysis.rejudged(duration: episode.duration)
        if rejudged.isSuspect != analysis.isSuspect {
            analysis = rejudged
            try? store.save(analysis)
        }

        // Scans from before wordless gaps were looked for find them in the saved transcript, rather than being redone
        if analysis.wordlessGaps == nil {
            let transcript = transcriptStore.transcript(for: episode.uuid, audioFileSize: analysis.audioFileSize)?.segments ?? []
            analysis.wordlessGaps = transcript.isEmpty ? [] : WordlessGap.between(analysis.spans, transcript: transcript)
            try? store.save(analysis)
        }

        if let matches = playbackState.withLock({ $0.analysisMatchesFile[episode.uuid] }) {
            return matches ? analysis : nil
        }

        let matches = analysis.audioFileSize == Self.fileSize(of: episode)
        playbackState.withLock { $0.analysisMatchesFile[episode.uuid] = matches }
        return matches ? analysis : nil
    }

    private func forgetFileMatch(for episodeUuid: String) {
        playbackState.withLock { $0.analysisMatchesFile[episodeUuid] = nil }
    }

    // MARK: - Queue

    @MainActor
    @objc private func episodeDownloaded(_ notification: Notification) {
        guard let uuid = notification.object as? String else { return }

        // A new download can have different ads inserted, so always start over
        forgetFileMatch(for: uuid)
        retention.clear(uuid)
        enqueue(uuid, force: true)
    }

    /// Notes when an episode is archived or its download deleted, so its data is kept for a day from then
    @MainActor
    @objc private func downloadStatusChanged(_ notification: Notification) {
        guard let uuid = notification.object as? String, let episode = dataManager.findBaseEpisode(uuid: uuid) else { return }

        if episode.downloaded(pathFinder: DownloadManager.shared) {
            retention.clear(uuid)
        } else if store.analysis(for: uuid) != nil || transcriptStore.episodeUuids().contains(uuid) || failureStore.failure(for: uuid) != nil {
            retention.recordRemoved(uuid)
        }
    }

    @MainActor
    @objc private func didBecomeActive() {
        isPaused = false
        backgroundTimeUsedUp = false
        scanMissing()
    }

    /// Playing keeps the app running in the background, so the playing episode and the next one up can be scanned again
    @objc private func playbackStarted() {
        Task { @MainActor in
            guard self.isPaused || self.backgroundTimeUsedUp else { return }

            self.isPaused = false
            self.backgroundTimeUsedUp = false
            self.scanMissing()
        }
    }

    /// Queues an episode for scanning. Without `force`, episodes already scanned for the file on disk are skipped.
    /// A scan the listener asked for is `requested`, and ignores the Up Next and battery limits.
    @MainActor
    func enqueue(_ episodeUuid: String, force: Bool = false, first: Bool = false, requested isRequested: Bool = false) {
        guard let episode = dataManager.findBaseEpisode(uuid: episodeUuid), isTranscribing(episode) else { return }

        // Being worked on already, maybe for a file that's just been replaced, so go again once that's done
        if working.contains(episodeUuid) {
            if force {
                rescanWhenDone.insert(episodeUuid)
                if isRequested {
                    requested.insert(episodeUuid)
                }
            }
            return
        }

        guard force || (!EpisodeAdAnalysis.countsAsScanned(currentAnalysis(for: episode)) && !hasKnownFailure(episode, classifiers: Self.classifiersKey(classifiers))) else { return }

        retryableFailures.remove(episodeUuid)
        if isRequested {
            requested.insert(episodeUuid)
        }
        // Whether it waits is decided when its turn comes, since Up Next and the battery may change before then
        let hasTranscript = transcriptStore.hasTranscript(for: episodeUuid, audioFileSize: Self.fileSize(of: episode))
        route(episodeUuid, to: hasTranscript ? (isFindingAds(episode) ? .findAds : .done) : .transcribe, first: first)
        processNextIfNeeded()
    }

    /// Moves an episode into the queue for its next stage, out of any other, or marks it as waiting
    @MainActor
    private func route(_ uuid: String, to step: ScanStep, first: Bool) {
        for stage in Stage.allCases {
            queues[stage]?.removeAll { $0 == uuid }
        }

        let stage: Stage
        switch step {
        case .transcribe:
            stage = .transcription
        case .findAds:
            stage = .detection
        case .wait(let status):
            statuses[uuid] = status
            return
        case .done:
            statuses[uuid] = nil
            return
        }

        if first {
            queues[stage]?.insert(uuid, at: 0)
        } else {
            queues[stage]?.append(uuid)
        }
        statuses[uuid] = .queued
    }

    /// Queues every downloaded episode that hasn't been scanned for the file on disk, playing and Up Next first, as far as
    /// the Up Next and battery limits allow. The rest are marked as waiting.
    ///
    /// A permanent failure isn't tried again, even after a relaunch, until the file or the classifiers change, so a transcript
    /// that can't be classified isn't sent and paid for over and over. `enqueue` with `force` still tries it on request.
    /// Failures that may clear up, like no network, are always retried.
    @MainActor
    func scanMissing() {
        guard isEnabled else { return }

        let downloaded = downloadedEpisodes()
        let downloadedUuids = Set(downloaded.map(\.uuid))
        // Kept for a day after an episode is archived or its download deleted, so it can still be looked at
        let withData = transcriptStore.episodeUuids().union(store.episodeUuids()).union(failureStore.episodeUuids()).union(errorLog.episodeUuids())
        let kept = retention.keptEpisodes(downloaded: downloadedUuids, withData: withData)
        transcriptStore.removeAll(except: kept)
        store.removeAll(except: kept)
        failureStore.removeAll(except: kept)
        errorLog.removeAll(except: kept)

        // Without a classifier every scan would fail, so wait for a key
        let classifiers = classifiers
        guard !classifiers.isEmpty else { return }

        let classifiersKey = Self.classifiersKey(classifiers)
        let episodes = downloaded.filter { isTranscribing($0) }
        let episodesByUuid = Dictionary(episodes.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        let analyses = Dictionary(episodes.compactMap { episode in currentAnalysis(for: episode).map { (episode.uuid, $0) } }, uniquingKeysWith: { first, _ in first })
        let skipped = Set(episodes.filter { analyses[$0.uuid].map { !$0.isDueRescan && !$0.isProvisional } ?? false || hasKnownFailure($0, classifiers: classifiersKey) }.map(\.uuid))
        let (nowPlaying, upNext) = currentUpNext()
        let ordered = Self.scanOrder(downloaded: episodes.map(\.uuid), upNext: Self.upNextOrder(nowPlaying: nowPlaying, upNext: upNext))
        let window = currentDetectionWindow()
        let imminent = Self.imminentEpisodes(nowPlaying: nowPlaying, upNext: upNext)
        let conditions = Self.currentConditions()

        // Collected and published once, since there can be hundreds of downloads
        var newStatuses = statuses
        var toScan: [Stage: [String]] = [.transcription: [], .detection: []]
        let working = working
        for uuid in ordered {
            guard !working.contains(uuid), !skipped.contains(uuid), let episode = episodesByUuid[uuid] else { continue }
            if case .failed = statuses[uuid], !retryableFailures.contains(uuid) {
                continue
            }

            let step = nextStep(for: episode, window: window, imminent: imminent, conditions: conditions)
            // An older analysis keeps being skipped until it can be scanned again, so it isn't shown as waiting
            if analyses[uuid] != nil, case .wait = step {
                continue
            }

            switch step {
            case .transcribe:
                toScan[.transcription]?.append(uuid)
                newStatuses[uuid] = .queued
            case .findAds:
                toScan[.detection]?.append(uuid)
                newStatuses[uuid] = .queued
            case .wait(let status):
                newStatuses[uuid] = status
            case .done:
                newStatuses[uuid] = nil
            }
        }

        // Everything just routed goes first, in scan order, ahead of anything queued some other way
        let routed = Set(toScan.values.joined())
        let waiting = Set(newStatuses.filter { $0.value == .waitingForUpNext || $0.value == .waitingForPower }.keys)
        for stage in Stage.allCases {
            queues[stage] = (toScan[stage] ?? []) + (queues[stage] ?? []).filter { !routed.contains($0) && !waiting.contains($0) }
        }
        if newStatuses != statuses {
            statuses = newStatuses
        }
        processNextIfNeeded()
    }

    /// Up Next comes first, in its order, then everything else in the order given
    static func scanOrder(downloaded: [String], upNext: [String]) -> [String] {
        let downloadedSet = Set(downloaded)
        let first = upNext.filter { downloadedSet.contains($0) }
        let firstSet = Set(first)
        return first + downloaded.filter { !firstSet.contains($0) }
    }

    /// Every downloaded episode, most recently downloaded first
    @MainActor
    func downloadedEpisodes() -> [BaseEpisode] {
        dataManager.findDownloadedEpisodes().filter { $0.downloaded(pathFinder: DownloadManager.shared) }
    }

    /// The episodes downloading now
    @MainActor
    func downloadingEpisodes() -> [BaseEpisode] {
        dataManager.findEpisodesWhere(customWhere: "episodeStatus = \(DownloadStatus.downloading.rawValue)", arguments: nil)
    }

    /// Every downloaded or downloading episode in the order they're scanned: the one playing, then Up Next, then the rest,
    /// downloading first, then most recently downloaded
    @MainActor
    func episodesInScanOrder() -> [BaseEpisode] {
        let downloading = downloadingEpisodes()
        let downloaded = downloadedEpisodes()
        let episodesByUuid = Dictionary((downloading + downloaded).map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        let (nowPlaying, upNext) = currentUpNext()
        return Self.listedEpisodes(downloading: downloading.map(\.uuid), downloaded: downloaded.map(\.uuid), upNext: Self.upNextOrder(nowPlaying: nowPlaying, upNext: upNext))
            .compactMap { episodesByUuid[$0] }
    }

    /// The Ad Zapping list: downloading and downloaded episodes, Up Next first
    static func listedEpisodes(downloading: [String], downloaded: [String], upNext: [String]) -> [String] {
        var seen = Set<String>()
        return scanOrder(downloaded: (downloading + downloaded).filter { seen.insert($0).inserted }, upNext: upNext)
    }

    /// How far a downloaded episode has got through scanning, which colours its tick in Up Next
    enum ScanProgress: Equatable {
        case downloaded
        case transcribed
        case adsFound
    }

    /// Nil when the episode's podcast isn't transcribed, so its tick stays as it always is. One that's only transcribed
    /// has nothing left to do once it is, so its tick goes back to how it always is then too.
    static func scanProgress(transcribes: Bool, findsAds: Bool, hasTranscript: Bool, hasAnalysis: Bool) -> ScanProgress? {
        guard transcribes else { return nil }
        guard findsAds else { return hasTranscript ? nil : .downloaded }
        if hasAnalysis {
            return .adsFound
        }
        return hasTranscript ? .transcribed : .downloaded
    }

    func scanProgress(for episode: BaseEpisode) -> ScanProgress? {
        Self.scanProgress(transcribes: isTranscribing(episode),
                          findsAds: isFindingAds(episode),
                          hasTranscript: transcriptStore.hasTranscript(for: episode.uuid, audioFileSize: Self.fileSize(of: episode)),
                          hasAnalysis: EpisodeAdAnalysis.countsAsScanned(currentAnalysis(for: episode)))
    }

    /// What an episode's scan is doing, for a row in Up Next to show
    enum ScanActivity: Equatable {
        /// `progress` runs from 0 to 1, once the first part of the transcript is in
        case transcribing(progress: Double?)
        case findingAds(since: Date?)

        var isTranscribing: Bool {
            if case .transcribing = self {
                return true
            }
            return false
        }
    }

    static func scanActivity(for status: Status?, findingAdsSince: Date? = nil) -> ScanActivity? {
        switch status {
        case .transcribing(let progress, _):
            .transcribing(progress: progress)
        case .classifying:
            .findingAds(since: findingAdsSince)
        default:
            nil
        }
    }

    /// How far through it is: how much is transcribed, like 43%, or how long finding the ads has taken, like 12s
    static func scanActivityDetail(_ activity: ScanActivity, now: Date) -> String? {
        switch activity {
        case .transcribing(let progress?):
            progress.localized(.percent)
        case .findingAds(let since?):
            Duration.seconds(max(0, Int(now.timeIntervalSince(since)))).formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
        default:
            nil
        }
    }

    /// When each episode started having its ads found, so Up Next can show how long it's taken
    @MainActor
    private(set) var findingAdsStarted: [String: Date] = [:]

    /// Why this download couldn't be scanned, if it failed for good
    @MainActor
    func scanFailure(for episode: BaseEpisode) -> AdScanFailure? {
        guard let failure = failureStore.failure(for: episode.uuid), failure.audioFileSize == Self.fileSize(of: episode) else { return nil }
        return failure
    }

    /// Every error this episode's scans have hit, oldest first, kept until a day after its download is gone
    @MainActor
    func scanErrors(for episode: BaseEpisode) -> [AdScanError] {
        errorLog.errors(for: episode.uuid)
    }

    @MainActor
    private func recordError(_ step: AdScanError.Step, error: Error, for uuid: String) {
        errorLog.record(step, message: error.localizedDescription, for: uuid)
        errorsVersion += 1
    }

    // MARK: - Transcripts

    /// Whether there's a transcript to show: of the download on disk, or of one archived or deleted within the last day
    func hasViewableTranscript(for episode: BaseEpisode, now: Date = Date()) -> Bool {
        if episode.downloaded(pathFinder: DownloadManager.shared) {
            return transcriptStore.hasTranscript(for: episode.uuid, audioFileSize: Self.fileSize(of: episode))
        }
        return retention.isKept(episode.uuid, now: now) && transcriptStore.episodeUuids().contains(episode.uuid)
    }

    /// The transcript `hasViewableTranscript` finds, or nil if there isn't one
    @MainActor
    func viewableTranscript(for episode: BaseEpisode) async -> [TranscriptSegment]? {
        guard hasViewableTranscript(for: episode) else { return nil }

        let isDownloaded = episode.downloaded(pathFinder: DownloadManager.shared)
        return await Self.loadViewableTranscript(episodeUuid: episode.uuid, downloadedFileSize: isDownloaded ? Self.fileSize(of: episode) : nil, isDownloaded: isDownloaded, from: transcriptStore)
    }

    /// A long transcript takes a moment to read, so it's read off the main thread
    @concurrent
    private static func loadViewableTranscript(episodeUuid: String, downloadedFileSize: UInt64?, isDownloaded: Bool, from transcriptStore: TranscriptStore) async -> [TranscriptSegment]? {
        guard isDownloaded else { return transcriptStore.latestTranscript(for: episodeUuid) }
        return transcriptStore.transcript(for: episodeUuid, audioFileSize: downloadedFileSize)?.segments
    }

    // MARK: - Checking Ads

    /// The words spoken in each ad, read from the transcript of the download the analysis was made from, or nil if it wasn't kept
    @MainActor
    func adTranscripts(for analysis: EpisodeAdAnalysis) async -> [AdSpan: AdTranscriptExcerpt]? {
        await Self.loadAdTranscripts(spans: analysis.spans, episodeUuid: analysis.episodeUuid, audioFileSize: analysis.audioFileSize, from: transcriptStore)
    }

    /// A long transcript takes a moment to read, so it's read off the main thread
    @concurrent
    private static func loadAdTranscripts(spans: [AdSpan], episodeUuid: String, audioFileSize: UInt64?, from transcriptStore: TranscriptStore) async -> [AdSpan: AdTranscriptExcerpt]? {
        guard let saved = transcriptStore.transcript(for: episodeUuid, audioFileSize: audioFileSize) else { return nil }
        return adTranscripts(of: spans, in: saved.segments)
    }

    /// The words whose middle falls within each ad, along with a few seconds either side so its edges can be checked
    static func adTranscripts(of spans: [AdSpan], in transcript: [TranscriptSegment], context: TimeInterval = 5) -> [AdSpan: AdTranscriptExcerpt] {
        // Lines without word timings count as one long word
        let words = transcript.flatMap { segment in
            segment.words.isEmpty ? [TimedWord(start: segment.start, end: segment.end, text: segment.text)] : segment.words
        }

        func text(from start: TimeInterval, to end: TimeInterval) -> String {
            words
                .filter { word in
                    let middle = (word.start + word.end) / 2
                    return middle >= start && middle < end
                }
                .map(\.text)
                .joined(separator: " ")
        }

        var excerpts: [AdSpan: AdTranscriptExcerpt] = [:]
        for span in spans {
            excerpts[span] = AdTranscriptExcerpt(before: text(from: span.start - context, to: span.start),
                                                 ad: text(from: span.start, to: span.end),
                                                 after: text(from: span.end, to: span.end + context))
        }
        return excerpts
    }

    /// Plays from just before an ad, and lets it play through once, so the listener can hear what was found
    @MainActor
    func play(_ span: AdSpan, in episode: BaseEpisode) {
        playbackState.withLock { $0.previewedSpans[episode.uuid] = span }

        let time = max(0, span.start - 3)
        let playbackManager = PlaybackManager.shared
        if playbackManager.isCurrentEpisode(uuid: episode.uuid) {
            playbackManager.seekTo(time: time, startPlaybackAfterSeek: true)
            return
        }

        // Like playing a bookmark, start the episode where the player should pick it up
        dataManager.saveEpisode(playedUpTo: time, episode: episode, updateSyncFlag: false)
        dataManager.saveEpisode(playingStatus: .inProgress, episode: episode, updateSyncFlag: false)
        PlaybackActionHelper.play(episode: episode)
    }

    @MainActor
    private func hasKnownFailure(_ episode: BaseEpisode, classifiers: String) -> Bool {
        failureStore.failure(for: episode.uuid)?.matches(audioFileSize: Self.fileSize(of: episode), classifiers: classifiers) == true
    }

    @MainActor
    func removeAnalysis(for episodeUuid: String) {
        cancelEarlyScan(episodeUuid)
        store.remove(episodeUuid)
        forgetFileMatch(for: episodeUuid)
        statuses[episodeUuid] = nil
        analysesVersion += 1
    }

    // MARK: - Processing

    @MainActor
    private var isIdle: Bool {
        working.isEmpty && queues.values.allSatisfy(\.isEmpty)
    }

    /// Starts each stage on its next episodes, while it has slots free
    @MainActor
    private func processNextIfNeeded() {
        for stage in Stage.allCases {
            startNext(stage)
        }

        updateBackgroundTask()
        if isIdle {
            resumeIdleWaiters()
        }
    }

    @MainActor
    private func startNext(_ stage: Stage) {
        guard !isPaused, isEnabled, let queue = queues[stage], !queue.isEmpty else { return }

        let onlyImminent = isPlayingInBackground
        let imminent = stage == .detection || onlyImminent ? imminentEpisodes() : []
        let toStart = Self.episodesToStart(queue: queue, running: working, slots: stage.slots - (running[stage]?.count ?? 0), imminent: imminent, onlyImminent: onlyImminent)
        let starting = Set(toStart)
        queues[stage]?.removeAll { starting.contains($0) }
        for uuid in toStart {
            running[stage, default: [:]][uuid] = Task {
                switch stage {
                case .transcription:
                    await transcribe(uuid)
                case .detection:
                    await findAds(uuid)
                }

                running[stage]?[uuid] = nil
                if rescanWhenDone.remove(uuid) != nil {
                    enqueue(uuid, force: true, first: true)
                }
                processNextIfNeeded()
            }
        }
    }

    /// Which queued episodes to start in the free slots: any `imminent` first, then the rest in queue order. Finding ads
    /// passes the one playing and the next one up, since the listener is about to hear their ads. Episodes already being
    /// worked on wait until that's done. With `onlyImminent`, as while playing in the background, the rest wait.
    static func episodesToStart(queue: [String], running: Set<String>, slots: Int, imminent: Set<String>, onlyImminent: Bool = false) -> [String] {
        guard slots > 0 else { return [] }

        let waiting = queue.filter { !running.contains($0) }
        let others = onlyImminent ? [] : waiting.filter { !imminent.contains($0) }
        return Array((waiting.filter { imminent.contains($0) } + others).prefix(slots))
    }

    /// Audio playing in the background keeps the app running, so only the episodes about to be heard are worked on
    @MainActor
    private var isPlayingInBackground: Bool {
        UIApplication.shared.applicationState == .background && PlaybackManager.shared.isPlaying
    }

    /// Transcribes an episode, then hands it to the detection stage if its ads are due to be found
    @MainActor
    private func transcribe(_ uuid: String) async {
        // Decided now rather than when queued, since Up Next and the battery may have changed since
        switch nextStep(for: uuid) {
        case .wait(let status):
            statuses[uuid] = status
            return
        case .findAds:
            route(uuid, to: .findAds, first: requested.contains(uuid))
            return
        case .done:
            statuses[uuid] = nil
            return
        case .transcribe, nil:
            break
        }

        retryableFailures.remove(uuid)
        let failureKey = failureKey(for: uuid)

        do {
            let inBackground = UIApplication.shared.applicationState == .background
            try await makeTranscript(uuid)
            FileLog.shared.addMessage("AdSkipping: transcribed \(uuid)\(inBackground ? " in the background" : "")")

            // It may have moved up Up Next while it was being transcribed
            switch nextStep(for: uuid) {
            case .findAds:
                route(uuid, to: .findAds, first: requested.contains(uuid))
            case .done:
                requested.remove(uuid)
                statuses[uuid] = nil
            default:
                statuses[uuid] = .waitingForUpNext
            }
        } catch where Task.isCancelled {
            // Interrupted, not failed, so pick it up again next time
            interrupted(uuid, in: .transcription)
            FileLog.shared.addMessage("AdSkipping: interrupted while transcribing \(uuid)")
        } catch {
            scanFailed(uuid, error: error, key: failureKey, step: .transcribing)
        }
    }

    /// Finds the ads in an episode's transcript, and places their edges
    @MainActor
    private func findAds(_ uuid: String) async {
        switch nextStep(for: uuid) {
        case .wait(let status):
            statuses[uuid] = status
            return
        case .transcribe:
            route(uuid, to: .transcribe, first: true)
            return
        case .done:
            statuses[uuid] = nil
            return
        case .findAds, nil:
            break
        }

        retryableFailures.remove(uuid)
        let failureKey = failureKey(for: uuid)

        do {
            guard let result = try await detectAds(uuid) else {
                // The transcript has gone, maybe with a re-download, so it needs making again
                route(uuid, to: .transcribe, first: true)
                return
            }

            failureStore.remove(uuid)
            requested.remove(uuid)
            statuses[uuid] = .finished(adCount: result.spans.count, classifier: result.classifier)
            FileLog.shared.addMessage("AdSkipping: \(result.classifier) found \(result.spans.count) ads in \(uuid)")
        } catch where Task.isCancelled {
            interrupted(uuid, in: .detection)
            FileLog.shared.addMessage("AdSkipping: interrupted while finding ads in \(uuid)")
        } catch {
            scanFailed(uuid, error: error, key: failureKey, step: .findingAds)
        }
    }

    /// Puts an interrupted episode back at the front of its queue, unless Ad Zapping was switched off, when it's picked
    /// up again once it's back on
    @MainActor
    private func interrupted(_ uuid: String, in stage: Stage) {
        guard isEnabled else {
            statuses[uuid] = nil
            return
        }

        queues[stage]?.insert(uuid, at: 0)
        statuses[uuid] = .queued
    }

    /// Captured before a stage starts, so a failure is tied to the file and classifiers it happened with
    @MainActor
    private func failureKey(for uuid: String) -> (classifiers: String, fileSize: UInt64?) {
        (Self.classifiersKey(classifiers), dataManager.findBaseEpisode(uuid: uuid).flatMap { Self.fileSize(of: $0) })
    }

    @MainActor
    private func scanFailed(_ uuid: String, error: Error, key: (classifiers: String, fileSize: UInt64?), step: AdScanError.Step) {
        requested.remove(uuid)
        statuses[uuid] = .failed(error.localizedDescription)
        recordError(step, error: error, for: uuid)
        if AdSkippingError.isRetryable(error) {
            retryableFailures.insert(uuid)
        } else if AdSkippingError.isPermanent(error) {
            let failure = AdScanFailure(audioFileSize: key.fileSize, classifiers: key.classifiers, message: error.localizedDescription, failedAt: Date())
            try? failureStore.save(failure, for: uuid)
        }
        FileLog.shared.addMessage("AdSkipping: failed to scan \(uuid): \(error)")
    }

    /// Transcribing a long episode takes a while, so ask for time to finish if the app is backgrounded while either stage
    /// is working. If that time runs out, see `backgroundTimeRanOut`.
    @MainActor
    private func updateBackgroundTask() {
        if working.isEmpty {
            endBackgroundTask()
        } else if backgroundTaskId == .invalid, !backgroundTimeUsedUp {
            backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "AdSkipping") { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }

                    self.backgroundTimeRanOut()
                    self.scheduleBackgroundScanningIfNeeded()
                    self.endBackgroundTask()
                }
            }
        }
    }

    enum BackgroundTimeOutcome: Equatable {
        /// Stop everything until the app is next active or playback starts, so iOS doesn't end the app
        case pause
        /// Playing keeps the app running, so carry on with the episodes about to be heard
        case carryOnWithImminent
    }

    static func whenBackgroundTimeRunsOut(isPlaying: Bool) -> BackgroundTimeOutcome {
        isPlaying ? .carryOnWithImminent : .pause
    }

    @MainActor
    private func backgroundTimeRanOut() {
        switch Self.whenBackgroundTimeRunsOut(isPlaying: PlaybackManager.shared.isPlaying) {
        case .pause:
            FileLog.shared.addMessage("AdSkipping: ran out of background time, pausing until the app is next active or playback starts")
            isPaused = true
            cancelWork()
        case .carryOnWithImminent:
            FileLog.shared.addMessage("AdSkipping: ran out of background time while playing, carrying on with the playing and next episodes")
            backgroundTimeUsedUp = true
            cancelWork(except: imminentEpisodes())
        }
    }

    @MainActor
    private func cancelWork(except kept: Set<String> = []) {
        running.values.flatMap { $0 }.filter { !kept.contains($0.key) }.forEach { $0.value.cancel() }
        earlyScans.filter { !kept.contains($0.key) }.forEach { $0.value.cancel() }
    }

    @MainActor
    private func endBackgroundTask() {
        guard backgroundTaskId != .invalid else { return }

        UIApplication.shared.endBackgroundTask(backgroundTaskId)
        backgroundTaskId = .invalid
    }

    /// Transcribes the download and saves the transcript for the detection stage
    @MainActor
    private func makeTranscript(_ uuid: String) async throws {
        guard let episode = dataManager.findBaseEpisode(uuid: uuid), episode.downloaded(pathFinder: DownloadManager.shared) else {
            throw AdSkippingError.notDownloaded
        }
        // Nothing is scanned without a key, so there's no point transcribing either
        guard !classifiers.isEmpty else {
            throw AdSkippingError.noClassifier
        }
        guard let transcriber = transcriberProvider() else {
            throw AdSkippingError.transcriptionUnavailable
        }

        let fileURL = URL(fileURLWithPath: episode.pathToDownloadedFile(pathFinder: DownloadManager.shared))
        let fileSize = Self.fileSize(of: episode)
        let clock = ContinuousClock()

        statuses[uuid] = .transcribing(progress: nil, timeLeft: nil)
        await onDeviceWork.acquire()
        defer {
            onDeviceWork.release()
        }

        let audioDuration = Self.audioDuration(of: fileURL)
        let started = clock.now
        let earlyScan = EarlyAdScanTrigger { [weak self] transcriptSoFar in
            Task { @MainActor in
                self?.startEarlyScan(uuid, transcriptSoFar: transcriptSoFar, fileURL: fileURL, fileSize: fileSize, audioDuration: audioDuration)
            }
        }
        // Podcasts don't record their language, so assume they're in the listener's
        let transcript = try await transcriber.transcribe(fileURL: fileURL, locale: Locale.current, transcriptSoFar: earlyScan.transcriptGrew) { [weak self] progress in
            Task { @MainActor in
                self?.transcriptionProgressed(uuid, progress: progress, since: started, clock: clock)
            }
        }
        // The transcriber only returns a finished transcript, so keep it even if the scan was cancelled as it finished,
        // and pick up from finding ads next time. Saved even when empty, so it isn't transcribed again only to come out empty.
        try? transcriptStore.save(transcript, for: uuid, audioFileSize: fileSize, audioDuration: audioDuration)
        try Task.checkCancellation()

        transcriptionTimes[uuid] = (clock.now - started).seconds

        guard !transcript.isEmpty else {
            throw AdSkippingError.emptyTranscript
        }
    }

    /// Finds the ads in the saved transcript, or returns nil if there isn't one for the file on disk
    @MainActor
    private func detectAds(_ uuid: String) async throws -> (spans: [AdSpan], classifier: String)? {
        guard let episode = dataManager.findBaseEpisode(uuid: uuid), episode.downloaded(pathFinder: DownloadManager.shared) else {
            throw AdSkippingError.notDownloaded
        }

        // The on-device model waits for the transcription stage, rather than running alongside it
        let onDeviceWork = onDeviceWork
        let classifiers = classifiers.map { classifier -> AdClassifier in
            classifier.runsOnDevice ? TakingTurnsClassifier(base: classifier, gate: onDeviceWork) : classifier
        }
        guard !classifiers.isEmpty else {
            throw AdSkippingError.noClassifier
        }

        let fileURL = URL(fileURLWithPath: episode.pathToDownloadedFile(pathFinder: DownloadManager.shared))
        let fileSize = Self.fileSize(of: episode)
        var timings = AdScanTimings()

        findingAdsStarted[uuid] = Date()
        statuses[uuid] = .classifying
        guard let saved = await Self.loadTranscript(episodeUuid: uuid, audioFileSize: fileSize, from: transcriptStore) else { return nil }
        let transcript = saved.segments
        timings.audioDuration = saved.audioDuration
        // Only known when it was transcribed this session
        timings.transcription = transcriptionTimes.removeValue(forKey: uuid)

        guard !transcript.isEmpty else {
            throw AdSkippingError.emptyTranscript
        }

        // The episode's duration isn't always known yet, but the transcript runs nearly to the end
        let duration = episode.duration > 0 ? episode.duration : transcript.last?.end ?? 0
        let analysis = try await analysis(of: transcript, in: episode, duration: duration, using: classifiers, fileURL: fileURL, fileSize: fileSize, timings: timings)

        FileLog.shared.addMessage("AdSkipping: timings for \(uuid): \(analysis.timings?.logDescription ?? "")")

        // This replaces any early scan, so one still going mustn't save over it
        cancelEarlyScan(uuid)
        let replaced = store.analysis(for: uuid)
        try store.save(analysis)
        if let replaced, replaced.isProvisional {
            carryOverRestorations(in: uuid, to: analysis.spans)
        }
        forgetFileMatch(for: uuid)
        analysesVersion += 1

        return (analysis.spans, analysis.classifier)
    }

    /// Finds the ads in a transcript and places their edges. `duration` is the whole episode's, even for an early scan of
    /// its start, so whether the ads look wrong is judged against all of it.
    @MainActor
    private func analysis(of transcript: [TranscriptSegment], in episode: BaseEpisode, duration: TimeInterval, using classifiers: [AdClassifier], fileURL: URL, fileSize: UInt64?, timings: AdScanTimings, transcribedUntil: TimeInterval? = nil) async throws -> EpisodeAdAnalysis {
        let clock = ContinuousClock()
        var timings = timings
        let podcastTitle = (episode as? Episode)?.parentPodcast(dataManager: dataManager)?.title
        let context = AdClassificationContext(podcastTitle: podcastTitle, episodeTitle: episode.title, duration: duration)

        var started = clock.now
        let classification: (spans: [AdSpan], classifier: AdClassifier, isSuspect: Bool)
        do {
            classification = try await Self.classify(transcript, context: context, using: classifiers)
        } catch let error as AdSkippingError {
            throw error
        } catch where !Task.isCancelled && !AdSkippingError.isRetryable(error) {
            // Like an answer that doesn't decode, which will be the same next time
            throw AdSkippingError.classifierFailed(error.localizedDescription)
        }
        let (foundSpans, classifier, isSuspect) = classification
        try Task.checkCancellation()
        timings.firstPass = (clock.now - started).seconds

        // Pin each edge to the exact word, then widen it over any jingle or pause in the audio
        let words = transcript.flatMap(\.words)
        started = clock.now
        let refinedSpans = try await AdBoundaryRefiner(classifier: classifier).refine(foundSpans, words: words, context: context)
        try Task.checkCancellation()
        timings.edgePass = (clock.now - started).seconds

        started = clock.now
        let snapped = await AudioBoundarySnapper.snap(refinedSpans, words: words, fileURL: fileURL)
        let snappedSpans = snapped.spans
        timings.audioSnapping = (clock.now - started).seconds
        timings.snappedEdges = snapped.movedEdges
        timings.edgeCount = refinedSpans.count * 2
        timings.audioUnreadable = !snapped.couldReadFile
        var spans = classifier.cleanedUp(snappedSpans, duration: context.duration, words: words)
        if let transcribedUntil {
            spans = EarlyAdScan.placed(spans, transcribedUntil: transcribedUntil)
        }

        return EpisodeAdAnalysis(version: EpisodeAdAnalysis.currentVersion,
                                 episodeUuid: episode.uuid,
                                 analyzedAt: Date(),
                                 classifier: classifier.identifier,
                                 audioFileSize: fileSize,
                                 transcriptSegmentCount: transcript.count,
                                 spans: spans,
                                 isSuspect: isSuspect,
                                 timings: timings,
                                 wordlessGaps: WordlessGap.between(spans, transcript: transcript),
                                 transcribedUntil: transcribedUntil)
    }

    // MARK: - Early Scan

    /// Finds the ads in the first few minutes of an episode that's still being transcribed, if its ads are due to be found,
    /// and saves them as a provisional analysis, which playback zaps straight away. It runs alongside transcription, so
    /// there's at most one at a time, outside the detection slots. A failure is kept with the episode's errors, but the full scan follows.
    @MainActor
    private func startEarlyScan(_ uuid: String, transcriptSoFar: [TranscriptSegment], fileURL: URL, fileSize: UInt64?, audioDuration: TimeInterval?) {
        guard isEnabled, earlyScans[uuid] == nil, let episode = dataManager.findBaseEpisode(uuid: uuid) else { return }

        let plan = Self.scanPlan(requested: requested.contains(uuid) || imminentEpisodes().contains(uuid), inDetectionWindow: currentDetectionWindow()?.contains(uuid) ?? true, hasTranscript: true, conditions: Self.currentConditions())
        guard EarlyAdScan.findsAdsOnceTranscribed(plan: plan, findsAds: isFindingAds(episode)) else { return }

        let classifiers = EarlyAdScan.classifiers(from: classifiers)
        guard !classifiers.isEmpty else {
            FileLog.shared.addMessage("AdSkipping: no early scan of \(uuid), since only the on-device model is available")
            return
        }

        let duration = episode.duration > 0 ? episode.duration : audioDuration ?? 0
        let transcribedUntil = transcriptSoFar.last?.end ?? 0
        var timings = AdScanTimings()
        timings.audioDuration = audioDuration

        earlyScans[uuid] = Task { @MainActor in
            defer {
                earlyScans[uuid] = nil
            }

            do {
                let analysis = try await analysis(of: transcriptSoFar, in: episode, duration: duration, using: classifiers, fileURL: fileURL, fileSize: fileSize, timings: timings, transcribedUntil: transcribedUntil)
                // The full scan may have finished first, or the scan been stopped
                try Task.checkCancellation()
                guard EarlyAdScan.canReplace(store.analysis(for: uuid), audioFileSize: fileSize) else { return }

                try store.save(analysis)
                forgetFileMatch(for: uuid)
                analysesVersion += 1
                FileLog.shared.addMessage("AdSkipping: early scan found \(analysis.spans.count) ads in \(uuid) from first \(Int(EarlyAdScan.transcriptLength / 60)) min")
            } catch where Task.isCancelled {
                FileLog.shared.addMessage("AdSkipping: early scan of \(uuid) stopped")
            } catch {
                recordError(.earlyScan, error: error, for: uuid)
                FileLog.shared.addMessage("AdSkipping: early scan of \(uuid) failed: \(error)")
            }
        }
    }

    @MainActor
    private func cancelEarlyScan(_ uuid: String) {
        earlyScans.removeValue(forKey: uuid)?.cancel()
    }

    /// Ads the listener un-zapped in the early result stay un-zapped in the full one, where they overlap
    private func carryOverRestorations(in uuid: String, to spans: [AdSpan]) {
        playbackState.withLock { state in
            guard let restored = state.restoredSpans[uuid] else { return }
            state.restoredSpans[uuid] = restored.union(EarlyAdScan.carriedOverRestorations(restored, to: spans))
        }
    }

    /// A long transcript takes a moment to read, so it's read off the main thread
    @concurrent
    private static func loadTranscript(episodeUuid: String, audioFileSize: UInt64?, from transcriptStore: TranscriptStore) async -> (segments: [TranscriptSegment], audioDuration: TimeInterval?)? {
        transcriptStore.transcript(for: episodeUuid, audioFileSize: audioFileSize)
    }

    /// Uses the first classifier that gives an answer, moving on only when one's answer can't be used.
    ///
    /// An implausible answer is kept and marked suspect rather than handed to a less reliable backup. A classifier that can't be
    /// reached stops the scan, since the backup's answer would be kept for good when the first one would work again soon.
    static func classify(_ transcript: [TranscriptSegment], context: AdClassificationContext, using classifiers: [AdClassifier]) async throws -> (spans: [AdSpan], classifier: AdClassifier, isSuspect: Bool) {
        var lastError: Error = AdSkippingError.noClassifier
        for classifier in classifiers {
            do {
                let spans = try await classifier.adSpans(in: transcript, context: context)
                let isSuspect = EpisodeAdAnalysis.looksWrong(spans, duration: context.duration)
                if isSuspect {
                    FileLog.shared.addMessage("AdSkipping: \(classifier.identifier) found \(spans.count) ads, which looks wrong, so they won't be skipped")
                }
                return (spans, classifier, isSuspect)
            } catch {
                try Task.checkCancellation()
                if AdSkippingError.isRetryable(error) {
                    throw error
                }
                FileLog.shared.addMessage("AdSkipping: \(classifier.identifier) failed, trying the next classifier: \(error)")
                lastError = error
            }
        }

        throw lastError
    }

    @MainActor
    private func transcriptionProgressed(_ uuid: String, progress: Double, since started: ContinuousClock.Instant, clock: ContinuousClock) {
        // Updates can arrive after the transcript is done
        guard case .transcribing = statuses[uuid] else { return }

        let elapsed = (clock.now - started).seconds
        let timeLeft = progress > 0.02 ? elapsed * (1 - progress) / progress : nil
        statuses[uuid] = .transcribing(progress: progress, timeLeft: timeLeft)
    }

    private static func audioDuration(of fileURL: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: fileURL) else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    private static func fileSize(of episode: BaseEpisode) -> UInt64? {
        let path = episode.pathToDownloadedFile(pathFinder: DownloadManager.shared)
        return (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value
    }

    // MARK: - Background Processing

    @MainActor
    @objc private func didEnterBackground() {
        scheduleBackgroundScanningIfNeeded()
    }

    @MainActor
    private func scheduleBackgroundScanningIfNeeded() {
        // Downloads waiting for power are transcribed by the task, which only runs while charging
        guard !isIdle || statuses.values.contains(.waitingForPower) else { return }

        // Transcription is heavy, so only carry on in the background while charging
        let request = BGProcessingTaskRequest(identifier: Self.backgroundTaskIdentifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            FileLog.shared.addMessage("AdSkipping: couldn't schedule background scanning: \(error)")
        }
    }

    @MainActor
    private func handleBackgroundTask(_ task: BGProcessingTask) {
        FileLog.shared.addMessage("AdSkipping: background scanning started")

        isPaused = false
        let work = Task { @MainActor in
            scanMissing()
            await waitUntilIdle()
            if !Task.isCancelled {
                task.setTaskCompleted(success: true)
            }
        }

        task.expirationHandler = { [weak self] in
            Task { @MainActor in
                FileLog.shared.addMessage("AdSkipping: background scanning ran out of time")
                work.cancel()
                self?.backgroundTimeRanOut()
                self?.resumeIdleWaiters()
                task.setTaskCompleted(success: false)
                self?.scheduleBackgroundScanningIfNeeded()
            }
        }
    }

    @MainActor
    private func resumeIdleWaiters() {
        idleContinuations.forEach { $0.resume() }
        idleContinuations = []
    }

    @MainActor
    private func waitUntilIdle() async {
        guard !isIdle else { return }

        await withCheckedContinuation { continuation in
            idleContinuations.append(continuation)
        }
    }
}

/// Lets one heavy on-device job run at a time, first come first served. Transcribing and the on-device model each use a
/// lot of memory and heat, so they take turns rather than running together.
@MainActor
final class OnDeviceWorkGate {
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard isBusy else {
            isBusy = true
            return
        }
        // Released straight to the next in line, so it stays busy
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// An on-device classifier that waits its turn with transcription, and with itself when several episodes have their ads found at once
struct TakingTurnsClassifier: AdClassifier {
    let base: AdClassifier
    let gate: OnDeviceWorkGate

    var identifier: String {
        base.identifier
    }

    var runsOnDevice: Bool {
        true
    }

    func adSpans(in transcript: [TranscriptSegment], context: AdClassificationContext) async throws -> [AdSpan] {
        await gate.acquire()
        defer {
            Task { @MainActor in gate.release() }
        }
        return try await base.adSpans(in: transcript, context: context)
    }

    func boundaryWordIndices(for requests: [AdBoundaryRequest]) async throws -> [Int?] {
        await gate.acquire()
        defer {
            Task { @MainActor in gate.release() }
        }
        return try await base.boundaryWordIndices(for: requests)
    }
}

private extension String {
    var nilIfEmptyString: String? {
        isEmpty ? nil : self
    }
}

private extension Duration {
    var seconds: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
