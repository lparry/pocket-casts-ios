import UIKit

/// The Transcribe Episodes and Find Ads switches in a podcast's settings, after Skip Last
extension PodcastSettingsViewController {
    /// Find Ads is greyed out while transcribing is off, so these rows have cells of their own, and one that's greyed out
    /// is never reused for a row of trunk's
    private static let adZappingSwitchCellId = "AdZappingSwitchCell"

    func adZappingCell(for row: TableRow, at indexPath: IndexPath) -> UITableViewCell {
        settingsTable.register(UINib(nibName: "SwitchCell", bundle: nil), forCellReuseIdentifier: Self.adZappingSwitchCellId)
        let cell = settingsTable.dequeueReusableCell(withIdentifier: Self.adZappingSwitchCellId, for: indexPath) as! SwitchCell
        let manager = AdSkippingManager.shared
        cell.cellSwitch.onTintColor = podcast.switchTintColor()
        cell.cellSwitch.removeTarget(nil, action: nil, for: .allEvents)

        if row == .transcribeEpisodes {
            cell.cellLabel.text = L10n.adSkippingTranscribeEpisodes
            cell.setImage(UIImage(systemName: "text.quote"))
            cell.cellSwitch.isOn = manager.isTranscribing(podcastUuid: podcast.uuid)
            cell.isLocked = true
            cell.cellSwitch.addTarget(self, action: #selector(adZappingTranscribeChanged(_:)), for: .valueChanged)
        } else {
            cell.cellLabel.text = L10n.adSkippingFindAds
            cell.setImage(UIImage(systemName: "forward.end"))
            cell.cellSwitch.isOn = manager.isFindingAds(podcastUuid: podcast.uuid)
            // Ads are found in the transcript, so there's nothing to find them in while transcribing is off
            cell.isLocked = manager.isTranscribing(podcastUuid: podcast.uuid)
            cell.cellSwitch.addTarget(self, action: #selector(adZappingFindAdsChanged(_:)), for: .valueChanged)
        }

        return cell
    }

    @objc private func adZappingTranscribeChanged(_ sender: UISwitch) {
        AdSkippingManager.shared.setTranscribing(sender.isOn, podcastUuid: podcast.uuid)
        // Find Ads turns on and off with it
        settingsTable.reloadData()
    }

    @objc private func adZappingFindAdsChanged(_ sender: UISwitch) {
        AdSkippingManager.shared.setFindingAds(sender.isOn, podcastUuid: podcast.uuid)
    }
}
