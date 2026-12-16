import Combine
import PocketCastsDataModel
import SwiftUI
import UIKit

/// The player's Ad Zapping tab, showing what was found in the playing episode
@MainActor
final class AdZappingPlayerTabController: PlayerItemViewController {
    private let controller = UIHostingController(rootView: AdZappingPlayerTab())

    override func loadView() {
        let view = UIStackView(arrangedSubviews: [controller.view])
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .clear
        controller.view.backgroundColor = .clear
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        addChild(controller)
        controller.didMove(toParent: self)
    }
}

extension AdZappingPlayerTabController {
    /// Takes the tab out of the large screen player before its tabs are rebuilt, as it does with its own tabs
    func removeFromLargeScreenTabs() {
        guard parent != nil else { return }
        willMove(toParent: nil)
        view.removeFromSuperview()
        removeFromParent()
    }
}

/// Ad Zapping for the playing episode, updated as it's scanned and when the episode changes
struct AdZappingPlayerTab: View {
    @State private var episode = PlaybackManager.shared.currentEpisode

    var body: some View {
        ScrollView {
            if let episode {
                VStack(alignment: .leading, spacing: 16) {
                    AdZappingDetails(episode: episode, showsStatus: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                // A different episode has its own transcripts to read
                .id(episode.uuid)
            }
        }
        // The player is always dark
        .environment(\.colorScheme, .dark)
        .tint(Color(PlayerColorHelper.playerHighlightColor01(episode: episode)))
        .onReceive(NotificationCenter.default.publisher(for: Constants.Notifications.playbackTrackChanged)) { _ in
            episode = PlaybackManager.shared.currentEpisode
        }
        .onReceive(NotificationCenter.default.publisher(for: Constants.Notifications.episodeDownloaded)) { _ in
            // The playing episode's copy needs to know it's downloaded now
            episode = PlaybackManager.shared.currentEpisode.flatMap { DataManager.shared.findBaseEpisode(uuid: $0.uuid) }
        }
    }
}

/// Ad Zapping in an episode's details, in the episode screen's theme, followed from downloading through to its ads
struct AdZappingEpisodeTab: View {
    @State var episode: BaseEpisode
    let themeType: Theme.ThemeType

    /// Bumped as the download progresses, so its progress is shown
    @State private var downloadProgressVersion = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AdZappingDetails(episode: episode, showsStatus: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            // Shown afresh as the download progresses, which the details don't watch for themselves
            .id(episode.downloading() ? downloadProgressVersion : -1)
        }
        .environment(\.colorScheme, themeType.isDark ? .dark : .light)
        .foregroundStyle(Color(ThemeColor.primaryText01(for: themeType)))
        .tint(Color(ThemeColor.primaryInteractive01(for: themeType)))
        .onReceive(NotificationCenter.default.publisher(for: Constants.Notifications.episodeDownloadStatusChanged)) { notification in
            reload(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: Constants.Notifications.episodeDownloaded)) { notification in
            reload(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: Constants.Notifications.downloadProgress)) { notification in
            guard notification.object as? String == episode.uuid else { return }
            downloadProgressVersion += 1
        }
    }

    /// The episode's copy needs to know when it's downloaded
    private func reload(_ notification: Notification) {
        guard notification.object as? String == episode.uuid, let latest = DataManager.shared.findBaseEpisode(uuid: episode.uuid) else { return }
        episode = latest
    }
}
