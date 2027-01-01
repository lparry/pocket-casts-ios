import PocketCastsDataModel
import PocketCastsServer
import UIKit

/// Finds out which of the episodes on screen are replays, one at a time. `RepeatEpisodeStore` remembers the answers and says
/// when it has found a replay.
@MainActor
final class ReplayFinder {
    /// Posted with the episode's uuid when its check has an answer, whichever it is
    static let checkFinished = Notification.Name("PCReplayCheckFinished")

    static let shared = ReplayFinder(checker: { episode in
        await RepeatEpisodeChecker().check(podcastUuid: episode.podcastUuid, episodeUuid: episode.uuid, title: episode.title, released: episode.publishedDate)
    })

    private let checker: (Episode) async -> RepeatCheckResult

    private var waiting: [(episode: Episode, isOnScreen: () -> Bool)] = []
    private var isChecking = false

    /// Episodes that have been checked since the app was launched
    private var checked = Set<String>()

    init(checker: @escaping (Episode) async -> RepeatCheckResult) {
        self.checker = checker
    }

    /// Episodes that are no longer on screen when it's their turn are left for the next time they are
    func check(_ episode: Episode, isOnScreen: @escaping () -> Bool) {
        guard needsCheck(episode) else { return }

        waiting.append((episode, isOnScreen))
        guard !isChecking else { return }

        isChecking = true
        Task {
            while !waiting.isEmpty {
                let next = waiting.removeFirst()
                guard needsCheck(next.episode), next.isOnScreen() else { continue }

                if await checker(next.episode) != .tryLater {
                    checked.insert(next.episode.uuid)
                    NotificationCenter.default.post(name: Self.checkFinished, object: next.episode.uuid)
                }
            }
            isChecking = false
        }
    }

    /// Checks the episode that a cell shows, for as long as the cell is on screen and still shows it
    func check<Cell: UIView>(_ episode: BaseEpisode?, in cell: Cell, currentEpisode: @escaping (Cell) -> BaseEpisode?) {
        guard let episode = episode as? Episode else { return }

        check(episode) { [weak cell] in
            guard let cell else { return false }
            return cell.window != nil && !cell.isHidden && currentEpisode(cell)?.uuid == episode.uuid
        }
    }

    /// Whether it isn't known yet if the episode is a replay. Files are never checked.
    func isUnchecked(_ episode: BaseEpisode) -> Bool {
        (episode as? Episode).map(needsCheck) ?? false
    }

    private func needsCheck(_ episode: Episode) -> Bool {
        !checked.contains(episode.uuid) && RepeatEpisodeStore.shared.isRepeat(episodeUuid: episode.uuid) == nil
    }
}

enum ReplayMark {
    static func isReplay(_ episode: BaseEpisode) -> Bool {
        RepeatEpisodeStore.shared.isRepeat(episodeUuid: episode.uuid) == true
    }

    /// Adds "• REPLAY" after the date
    @MainActor
    static func add(to label: UILabel, episode: BaseEpisode, tintColor: UIColor?) {
        guard isReplay(episode), let date = label.attributedText else { return }

        let text = NSMutableAttributedString(attributedString: date)
        text.append(NSAttributedString(string: " • "))
        text.append(NSAttributedString(string: L10n.episodeIndicatorReplay.localizedUppercase, attributes: tintColor.map { [.foregroundColor: $0] }))
        label.attributedText = text
    }
}
