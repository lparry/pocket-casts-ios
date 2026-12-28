import Foundation

/// Pausing auto add to Up Next for a podcast until a date
extension ServerSettings {
    static func autoAddPausedUntilKey(podcastUuid: String) -> String {
        "AutoAddToUpNextPausedUntil-\(podcastUuid)"
    }

    /// The date the podcast's pause ends, or `nil` if it isn't paused now
    public static func autoAddPausedUntil(podcastUuid: String, now: Date = Date(), defaults: UserDefaults = .standard) -> Date? {
        guard let date = storedPauseEnd(podcastUuid: podcastUuid, defaults: defaults), date > now else { return nil }
        return date
    }

    /// Pauses auto add for the podcast until `date`, or ends its pause if `date` is `nil`
    public static func setAutoAddPausedUntil(_ date: Date?, podcastUuid: String, defaults: UserDefaults = .standard) {
        let key = autoAddPausedUntilKey(podcastUuid: podcastUuid)
        if let date {
            defaults.set(date, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// Whether a new episode has to stay out of Up Next because of its podcast's pause.
    ///
    /// Episodes published before the pause ended are skipped for good, even if they're only found after it. The end date is
    /// kept for this reason once it has passed.
    static func isAutoAddPaused(podcastUuid: String, episodePublished: Date?, now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard let pauseEnd = storedPauseEnd(podcastUuid: podcastUuid, defaults: defaults) else { return false }
        if now < pauseEnd { return true }
        guard let episodePublished else { return false }
        return episodePublished < pauseEnd
    }

    private static func storedPauseEnd(podcastUuid: String, defaults: UserDefaults) -> Date? {
        defaults.object(forKey: autoAddPausedUntilKey(podcastUuid: podcastUuid)) as? Date
    }
}
