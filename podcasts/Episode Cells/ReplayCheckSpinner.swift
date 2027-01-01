import PocketCastsDataModel
import UIKit

/// Spins after the text of a date label, where the replay mark goes, until the episode has been checked for being a replay
final class ReplayCheckSpinner: UIActivityIndicatorView {
    private weak var label: UILabel?
    private var afterText: NSLayoutConstraint?

    init(after label: UILabel) {
        self.label = label
        super.init(style: .medium)

        transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        translatesAutoresizingMaskIntoConstraints = false
        label.addSubview(self)
        let afterText = leadingAnchor.constraint(equalTo: label.leadingAnchor)
        afterText.priority = .defaultHigh
        self.afterText = afterText
        NSLayoutConstraint.activate([
            afterText,
            trailingAnchor.constraint(lessThanOrEqualTo: label.trailingAnchor),
            centerYAnchor.constraint(equalTo: label.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Call this after setting the label's text
    func update(for episode: BaseEpisode, color: UIColor?) {
        self.color = color
        updatePosition()
        if ReplayFinder.shared.isUnchecked(episode) {
            startAnimating()
        } else {
            stopAnimating()
        }
    }

    func updatePosition() {
        afterText?.constant = label?.intrinsicContentSize.width ?? 0
    }
}
