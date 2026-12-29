import Foundation
import PocketCastsUtils
import UIKit

/// How much time Ad Zapping has saved, kept only on this device. Zaps also count towards the synced Auto Skipping stat,
/// which can't tell them apart from skipped intros and outros, so this is the part of it that was ads.
final class AdZapStats {
    static let shared = AdZapStats()

    static let timeSavedDefaultsKey = "AdZappingTimeSaved"

    private let defaults: UserDefaults
    /// The stretches zapped in each episode since the app launched, to know how much to take off if one is un-zapped
    private let zapped = Mutex<[String: [Range<TimeInterval>]]>([:])

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var timeSaved: TimeInterval {
        defaults.double(forKey: Self.timeSavedDefaultsKey)
    }

    func addZap(from start: TimeInterval, to end: TimeInterval, in episodeUuid: String) {
        guard end > start else { return }

        zapped.withLock { zapped in
            // Zapping the same ad on another listen saves its time again, and only that zap can still be undone
            zapped[episodeUuid] = Self.removing(start..<end, from: zapped[episodeUuid] ?? []) + [start..<end]
            defaults.set(timeSaved + end - start, forKey: Self.timeSavedDefaultsKey)
        }
    }

    /// Takes off the time saved by zapping these ads, and anything between them that was zapped along with them
    func removeZaps(of spans: [AdSpan], in episodeUuid: String) {
        guard let start = spans.map(\.start).min(), let end = spans.map(\.end).max(), end > start else { return }

        zapped.withLock { zapped in
            guard let before = zapped[episodeUuid] else { return }

            let after = Self.removing(start..<end, from: before)
            zapped[episodeUuid] = after
            defaults.set(max(timeSaved - Self.length(of: before) + Self.length(of: after), 0), forKey: Self.timeSavedDefaultsKey)
        }
    }

    private static func removing(_ removed: Range<TimeInterval>, from ranges: [Range<TimeInterval>]) -> [Range<TimeInterval>] {
        ranges.flatMap { range in
            [range.clamped(to: -TimeInterval.infinity..<removed.lowerBound), range.clamped(to: removed.upperBound..<TimeInterval.infinity)].filter { !$0.isEmpty }
        }
    }

    private static func length(of ranges: [Range<TimeInterval>]) -> TimeInterval {
        ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
    }
}

extension StatsCell {
    /// How many rows Ad Zapping adds to the Stats screen's time saved section
    static let adZappingRowCount = 1

    /// Fills in the row below Auto Skipping on the Stats screen, for the part of that time that was zapped ads
    func showingAdZappingTime(_ stats: AdZapStats = .shared) -> StatsCell {
        statName.text = L10n.adSkippingStats
        statsIcon.image = UIImage(systemName: "forward.end")
        statValue.text = stats.timeSaved.localizedTimeDescription ?? L10n.statsTimeZeroSeconds
        statValue.style = .primaryText02
        return self
    }
}
