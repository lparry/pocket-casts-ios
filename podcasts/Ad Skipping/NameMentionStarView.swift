import Combine
import PocketCastsDataModel
import UIKit

/// A purple star on the corner of an Up Next row's artwork, shown when the episode's transcript mentions one of
/// `NameMentions.phrases`. It checks again whenever Ad Zapping's status for the episode changes, which is how it
/// hears that a transcript has just been saved.
final class NameMentionStarView: UIImageView {
    private var episodeUuid: String?
    private var status: AdSkippingManager.Status?
    private var statusesSubscription: AnyCancellable?

    /// Shows the star for `episode` on `artwork`, adding it the first time. Call whenever the row is given an episode.
    static func show(on artwork: UIView, for episode: BaseEpisode) {
        let star = artwork.subviews.lazy.compactMap { $0 as? NameMentionStarView }.first ?? NameMentionStarView(on: artwork)
        star.show(episode)
    }

    private init(on artwork: UIView) {
        super.init(frame: .zero)

        image = UIImage(systemName: "star.fill")
        tintColor = .systemPurple
        contentMode = .scaleAspectFit
        isHidden = true
        // An outline keeps it visible on purple artwork
        layer.shadowColor = UIColor.white.cgColor
        layer.shadowOpacity = 1
        layer.shadowRadius = 1
        layer.shadowOffset = .zero
        translatesAutoresizingMaskIntoConstraints = false
        artwork.addSubview(self)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalTo: artwork.widthAnchor, multiplier: 0.35),
            heightAnchor.constraint(equalTo: widthAnchor),
            topAnchor.constraint(equalTo: artwork.topAnchor, constant: 2),
            trailingAnchor.constraint(equalTo: artwork.trailingAnchor, constant: -2)
        ])

        // Published before it changes, so the new statuses are passed along
        statusesSubscription = AdSkippingManager.shared.$statuses
            .receive(on: DispatchQueue.main)
            .sink { [weak self] statuses in
                guard let self, let episodeUuid, statuses[episodeUuid] != status else { return }

                status = statuses[episodeUuid]
                refresh()
            }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func show(_ episode: BaseEpisode) {
        if episode.uuid != episodeUuid {
            isHidden = true
        }
        episodeUuid = episode.uuid
        status = AdSkippingManager.shared.statuses[episode.uuid]
        refresh()
    }

    private func refresh() {
        // Read again, as the row may have been given an episode from before it finished downloading
        guard let episodeUuid, let episode = DataManager.shared.findBaseEpisode(uuid: episodeUuid), episode.downloaded(pathFinder: DownloadManager.shared) else {
            isHidden = true
            return
        }

        let downloadPath = episode.pathToDownloadedFile(pathFinder: DownloadManager.shared)
        Task.detached(priority: .utility) { [weak self] in
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: downloadPath)[.size] as? NSNumber)?.uint64Value
            let mentions = NameMentions.shared.mentions(episodeUuid: episodeUuid, audioFileSize: fileSize) ?? false
            await MainActor.run {
                // The row may have moved on to another episode while the transcript was read
                guard let self, self.episodeUuid == episodeUuid else { return }
                self.isHidden = !mentions
            }
        }
    }
}
