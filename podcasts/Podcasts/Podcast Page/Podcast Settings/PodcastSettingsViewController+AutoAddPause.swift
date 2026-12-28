import PocketCastsServer
import PocketCastsUtils
import UIKit

extension PodcastSettingsViewController {
    func autoAddPauseCell(_ cell: DisclosureCell) -> UITableViewCell {
        let pausedUntil = ServerSettings.autoAddPausedUntil(podcastUuid: podcast.uuid)
        cell.cellLabel.text = L10n.settingsAutoAddPauseUntil
        cell.setImage(imageName: nil)
        cell.showSecondaryLabel = true
        cell.cellSecondaryLabel.text = pausedUntil.map { DateFormatHelper.shared.longLocalizedFormat($0) } ?? L10n.off
        return cell
    }

    func showAutoAddPausePicker() {
        let podcastUuid = podcast.uuid
        let view = AutoAddPauseView(pausedUntil: ServerSettings.autoAddPausedUntil(podcastUuid: podcastUuid)) { [weak self] date in
            ServerSettings.setAutoAddPausedUntil(date, podcastUuid: podcastUuid)
            self?.settingsTable.reloadData()
        }

        let controller = ThemedHostingController(rootView: view, background: \.primaryUi01)
        present(controller, animated: true)
    }
}
