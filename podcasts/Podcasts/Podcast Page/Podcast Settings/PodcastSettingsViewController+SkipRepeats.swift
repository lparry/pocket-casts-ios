import PocketCastsServer
import UIKit

extension PodcastSettingsViewController {
    private static let skipRepeatsCellId = "SkipRepeatsCell"

    func skipRepeatsCell(_ tableView: UITableView, for indexPath: IndexPath) -> UITableViewCell {
        // Its own identifier keeps its switch from being reused by the other switch rows, with this row's action still on it
        tableView.register(UINib(nibName: "SwitchCell", bundle: nil), forCellReuseIdentifier: Self.skipRepeatsCellId)
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.skipRepeatsCellId, for: indexPath) as! SwitchCell
        cell.cellLabel.text = L10n.settingsAutoAddSkipRepeats
        cell.cellSwitch.onTintColor = podcast.switchTintColor()
        cell.setNoImage()
        cell.cellSwitch.isOn = ServerSettings.autoAddSkipsRepeats(podcastUuid: podcast.uuid)

        cell.cellSwitch.removeTarget(self, action: #selector(skipRepeatsChanged(_:)), for: .valueChanged)
        cell.cellSwitch.addTarget(self, action: #selector(skipRepeatsChanged(_:)), for: .valueChanged)

        return cell
    }

    @objc private func skipRepeatsChanged(_ sender: UISwitch) {
        if sender.isOn, !RepeatEpisodeChecker.isAvailable {
            sender.setOn(false, animated: true)
            SJUIUtils.showAlert(title: L10n.settingsAutoAddSkipRepeats, message: L10n.settingsAutoAddSkipRepeatsUnavailable, from: self)
        }
        ServerSettings.setAutoAddSkipsRepeats(sender.isOn, podcastUuid: podcast.uuid)
    }
}
