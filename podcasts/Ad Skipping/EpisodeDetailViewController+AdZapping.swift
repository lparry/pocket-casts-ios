import UIKit

/// The Ad Zapping tab in an episode's details, beside Details and Bookmarks
extension EpisodeDetailViewController {
    /// Ad Zapping for the episode, always shown, so a scan that failed can be seen and tried again from here, and an
    /// episode that isn't downloaded says so
    func makeAdZappingController() -> UIViewController? {
        ThemedHostingController(rootView: AdZappingEpisodeTab(episode: episode, themeType: themeOverride ?? Theme.shared.activeTheme))
    }

    /// The tab, beside Details and Bookmarks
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
