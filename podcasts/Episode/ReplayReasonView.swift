import PocketCastsDataModel
import PocketCastsServer
import PocketCastsUtils
import UIKit

/// The card in an episode's details that shows what made it a replay
final class ReplayReasonView: UIView {
    let details = ThemeableLabel()

    private let title = ThemeableLabel()
    private let card = RoundedBorderView()

    /// Shows the card below the given view of a stack view, or takes it away if there's no reason to show
    static func update(below view: UIView, episode: BaseEpisode, themeOverride: Theme.ThemeType?) {
        guard let stackView = view.superview as? UIStackView else { return }

        let existing = stackView.arrangedSubviews.lazy.compactMap { $0 as? ReplayReasonView }.first
        guard let reason = RepeatEpisodeStore.shared.repeatReason(episodeUuid: episode.uuid) else {
            existing?.removeFromSuperview()
            return
        }

        let reasonView = existing ?? ReplayReasonView()
        if existing == nil, let index = stackView.arrangedSubviews.firstIndex(of: view) {
            stackView.insertArrangedSubview(reasonView, at: index + 1)
        }
        reasonView.show(reason, themeOverride: themeOverride)
    }

    private init() {
        super.init(frame: .zero)

        title.text = L10n.episodeReplayReasonTitle
        title.style = .primaryText01
        title.font = UIFont.font(ofSize: 16, weight: .medium, scalingWith: .callout)
        details.style = .primaryText02
        details.font = UIFont.font(ofSize: 14, weight: .medium, scalingWith: .subheadline)
        for label in [title, details] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }

        card.cornerRadius = 8

        let labels = UIStackView(arrangedSubviews: [title, details])
        labels.axis = .vertical
        labels.spacing = 4
        card.addSubview(labels)
        labels.anchorToAllSidesOf(view: card, padding: 12)
        addSubview(card)
        card.anchorToAllSidesOf(view: self, padding: 12)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func show(_ reason: RepeatReason, themeOverride: Theme.ThemeType?) {
        card.getBorderColor = { AppTheme.episodeMessageBorderColor(for: themeOverride) }
        card.getBgColor = { AppTheme.episodeMessageBackgroundColor(for: themeOverride) }
        title.themeOverride = themeOverride
        details.themeOverride = themeOverride

        details.text = if let earlierRelease = reason.earlierRelease {
            if let podcast = reason.podcast {
                L10n.episodeReplayReasonOtherPodcast(podcast, DateFormatHelper.shared.longLocalizedFormat(earlierRelease))
            } else {
                L10n.episodeReplayReasonSimilarEpisode(DateFormatHelper.shared.longLocalizedFormat(earlierRelease))
            }
        } else {
            ([reason.model.map(L10n.episodeReplayReasonModel)].compactMap { $0 } + reason.sentences.map { "“\($0)”" }).joined(separator: "\n")
        }
    }
}
