import Combine
import PocketCastsDataModel
import UIKit

/// Shows in an Up Next row while its episode is being transcribed or having its ads found, with how far through it is:
/// how much is transcribed, or how long finding the ads has taken. It sits beside the download indicators, and while
/// it's showing, the download spinner spins and the downloaded tick hides, as if the episode were still downloading.
/// The rest of the time it colours the tick by how far the scan has got: red when only downloaded, orange once
/// transcribed, and the usual green once the ads are found, or when the podcast isn't scanned.
final class AdActivityIndicatorView: UIStackView {
    var episodeUuid: String? {
        didSet {
            guard episodeUuid != oldValue else { return }
            activity = activity(in: AdSkippingManager.shared.statuses)
        }
    }

    private let imageView = UIImageView()
    private let label = UILabel()
    private weak var downloadedIndicator: UIImageView?
    private weak var spinner: UIActivityIndicatorView?
    /// The tick as the row's nib sets it, which is already green
    private let usualTick: UIImage?
    private let onChange: () -> Void

    private var activity: AdSkippingManager.ScanActivity?
    private var statusesSubscription: AnyCancellable?
    /// Counts up how long finding the ads has taken
    private var clock: Timer?

    /// Adds itself after `downloadedIndicator` in its stack view. `onChange` is called when the activity starts or stops,
    /// so the row can show its download state again.
    init(beside downloadedIndicator: UIImageView, spinner: UIActivityIndicatorView, onChange: @escaping () -> Void) {
        self.downloadedIndicator = downloadedIndicator
        self.spinner = spinner
        usualTick = downloadedIndicator.image
        self.onChange = onChange
        super.init(frame: .zero)

        spacing = 4
        alignment = .center
        isHidden = true
        imageView.contentMode = .scaleAspectFit
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
        // Stays the size of its symbol, so any spare width in the row goes to the row's own text, after this
        imageView.setContentHuggingPriority(.required, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addArrangedSubview(imageView)
        addArrangedSubview(label)
        setContentHuggingPriority(.required, for: .horizontal)

        if let stackView = downloadedIndicator.superview as? UIStackView, let index = stackView.arrangedSubviews.firstIndex(of: downloadedIndicator) {
            stackView.insertArrangedSubview(self, at: index + 1)
        }

        // Published before it changes, so the new statuses are passed along
        statusesSubscription = AdSkippingManager.shared.$statuses
            .receive(on: DispatchQueue.main)
            .sink { [weak self] statuses in
                guard let self else { return }

                let activity = activity(in: statuses)
                guard activity != self.activity else { return }

                self.activity = activity
                onChange()
            }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Call whenever the row shows its download state, after it's set the download indicators
    func update(isDownloaded: Bool) {
        guard isDownloaded, let activity else {
            isHidden = true
            stopClock()
            cell?.accessibilityValue = nil
            colourTick(isDownloaded ? scanProgress() : nil)
            return
        }

        show(activity)
    }

    private func scanProgress() -> AdSkippingManager.ScanProgress? {
        guard let episodeUuid, let episode = DataManager.shared.findBaseEpisode(uuid: episodeUuid) else { return nil }
        return AdSkippingManager.shared.scanProgress(for: episode)
    }

    func colourTick(_ progress: AdSkippingManager.ScanProgress?) {
        switch progress {
        case .downloaded:
            downloadedIndicator?.image = usualTick?.withRenderingMode(.alwaysTemplate)
            downloadedIndicator?.tintColor = .systemRed
        case .transcribed:
            downloadedIndicator?.image = usualTick?.withRenderingMode(.alwaysTemplate)
            downloadedIndicator?.tintColor = .systemOrange
        case .adsFound, nil:
            downloadedIndicator?.image = usualTick
        }
    }

    func show(_ activity: AdSkippingManager.ScanActivity) {
        self.activity = activity
        let color = spinner?.color ?? .secondaryLabel
        imageView.tintColor = color
        label.textColor = color
        imageView.image = UIImage(systemName: activity.isTranscribing ? "waveform" : "text.magnifyingglass")
        isHidden = false
        downloadedIndicator?.isHidden = true
        spinner?.isHidden = false
        spinner?.startAnimating()

        if case .findingAds(let since?) = activity {
            startClock(since: since)
        } else {
            stopClock()
        }
        showDetail()
    }

    private func activity(in statuses: [String: AdSkippingManager.Status]) -> AdSkippingManager.ScanActivity? {
        guard let episodeUuid else { return nil }
        return AdSkippingManager.scanActivity(for: statuses[episodeUuid], findingAdsSince: AdSkippingManager.shared.findingAdsStarted[episodeUuid])
    }

    private func showDetail() {
        guard let activity else { return }

        let detail = AdSkippingManager.scanActivityDetail(activity, now: Date())
        label.text = detail
        label.isHidden = detail == nil
        // The row is read out as a whole, so what it's doing goes on the row
        let description = activity.isTranscribing ? L10n.adSkippingStatusTranscribing : L10n.adSkippingStatusClassifying
        cell?.accessibilityValue = [description, detail].compactMap { $0 }.joined(separator: " ")
    }

    private var cell: UITableViewCell? {
        sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 as? UITableViewCell }.first
    }

    private func startClock(since: Date) {
        guard clock == nil else { return }

        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.showDetail()
            }
        }
    }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
    }
}
