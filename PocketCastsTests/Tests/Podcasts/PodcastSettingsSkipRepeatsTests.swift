@testable import podcasts
@testable import PocketCastsServer
import PocketCastsDataModel
import XCTest

@MainActor
final class PodcastSettingsSkipRepeatsTests: XCTestCase {
    private let podcast = Podcast()

    override func setUp() async throws {
        podcast.uuid = "podcast-settings-skip-repeats"
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: ServerSettings.autoAddSkipsRepeatsKey(podcastUuid: podcast.uuid))
    }

    func testTheRowIsOnlyThereWhenAddToUpNextIsOn() throws {
        podcast.setAutoAddToUpNext(setting: .off)
        XCTAssertNil(try skipRepeatsCell())

        podcast.setAutoAddToUpNext(setting: .addLast)
        XCTAssertNotNil(try skipRepeatsCell())
    }

    func testTheSwitchShowsAndChangesTheSetting() throws {
        podcast.setAutoAddToUpNext(setting: .addLast)
        ServerSettings.setAutoAddSkipsRepeats(true, podcastUuid: podcast.uuid)

        let cell = try XCTUnwrap(skipRepeatsCell())
        XCTAssertTrue(cell.cellSwitch.isOn)

        cell.cellSwitch.isOn = false
        cell.cellSwitch.sendActions(for: .valueChanged)
        XCTAssertFalse(ServerSettings.autoAddSkipsRepeats(podcastUuid: podcast.uuid))
    }

    /// Every row is loaded, so that this also fails if the extra row breaks another one
    private func skipRepeatsCell() throws -> SwitchCell? {
        let controller = PodcastSettingsViewController(podcast: podcast)
        controller.loadViewIfNeeded()
        let table = try XCTUnwrap(controller.settingsTable)
        self.controller = controller

        let cells = (0 ..< controller.numberOfSections(in: table)).flatMap { section in
            (0 ..< controller.tableView(table, numberOfRowsInSection: section)).map { row in
                controller.tableView(table, cellForRowAt: IndexPath(row: row, section: section))
            }
        }
        return cells.compactMap { $0 as? SwitchCell }.first { $0.cellLabel.text == L10n.settingsAutoAddSkipRepeats }
    }

    /// The switch doesn't keep its target alive
    private var controller: PodcastSettingsViewController?
}
