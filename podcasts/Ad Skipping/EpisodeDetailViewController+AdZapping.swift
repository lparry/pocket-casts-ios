import UIKit

/// The Ad Zapping tab in an episode's details, beside Details and Bookmarks
extension EpisodeDetailViewController {
    /// Ad Zapping for the episode, from when it starts downloading, or while there's a scan or transcript from a download
    /// removed in the last day
    func makeAdZappingController() -> UIViewController? {
        let manager = AdSkippingManager.shared
        guard AdSkippingManager.showsEpisodeTab(hasData: manager.viewableAnalysis(for: episode) != nil || manager.hasViewableTranscript(for: episode),
                                                isDownloading: episode.downloading(),
                                                isDownloaded: episode.downloaded(pathFinder: DownloadManager.shared)) else { return nil }
        return ThemedHostingController(rootView: AdZappingEpisodeTab(episode: episode, themeType: themeOverride ?? Theme.shared.activeTheme))
    }

    /// The tab, if the episode has Ad Zapping to show
    var adZappingTabs: [EpisodeTabsViewModel.Tab] {
        adZappingController == nil ? [] : [.init(title: L10n.adSkippingTitle)]
    }

    /// Adds the Ad Zapping page after the Bookmarks page, hidden until the screen appears, like Bookmarks
    func addAdZappingPage(topPadding: CGFloat) {
        guard let adZappingController, let adZappingView = adZappingController.view else { return }

        adZappingView.translatesAutoresizingMaskIntoConstraints = false
        adZappingView.isHidden = true
        containerScrollView.addPage(adZappingView, padding: .init(top: topPadding, left: 0, bottom: 0, right: 0))
        addChild(adZappingController)
        adZappingController.didMove(toParent: self)
    }
}
