import PocketCastsUtils
import XCTest
@testable import podcasts

final class AdZapStatsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var stats: AdZapStats!
    private let suiteName = "AdZapStatsTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        stats = AdZapStats(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testAddsUpZapsAndKeepsThemAcrossLaunches() {
        stats.addZap(from: 10, to: 40, in: "one")
        stats.addZap(from: 100, to: 160, in: "one")
        stats.addZap(from: 10, to: 20, in: "two")

        XCTAssertEqual(stats.timeSaved, 100)
        XCTAssertEqual(AdZapStats(defaults: defaults).timeSaved, 100)
    }

    func testUndoingAZapTakesItsTimeOff() {
        stats.addZap(from: 100, to: 130, in: "one")
        // Zapped from part way in, so only what was skipped comes off
        stats.addZap(from: 15, to: 70, in: "one")

        stats.removeZaps(of: [ad(10, 40), ad(42, 70)], in: "one")

        XCTAssertEqual(stats.timeSaved, 30)
    }

    func testUnzappingOneOfTheAdsInAZapTakesOnlyItsTimeOff() {
        stats.addZap(from: 10, to: 70, in: "one")

        stats.removeZaps(of: [ad(40, 70)], in: "one")
        XCTAssertEqual(stats.timeSaved, 30)

        stats.removeZaps(of: [ad(10, 40)], in: "one")
        XCTAssertEqual(stats.timeSaved, 0)
    }

    func testUndoingTwiceOrInAnotherEpisodeTakesNothingMoreOff() {
        stats.addZap(from: 10, to: 40, in: "one")
        stats.addZap(from: 10, to: 40, in: "two")

        stats.removeZaps(of: [ad(10, 40)], in: "one")
        stats.removeZaps(of: [ad(10, 40)], in: "one")
        stats.removeZaps(of: [ad(10, 40)], in: "three")

        XCTAssertEqual(stats.timeSaved, 30)
    }

    func testUndoingAZapOnASecondListenKeepsTheFirst() {
        stats.addZap(from: 10, to: 40, in: "one")
        stats.addZap(from: 10, to: 40, in: "one")
        XCTAssertEqual(stats.timeSaved, 60)

        stats.removeZaps(of: [ad(10, 40)], in: "one")

        XCTAssertEqual(stats.timeSaved, 30)
    }

    @MainActor
    func testTheStatsScreenShowsItBelowAutoSkipping() throws {
        let key = AdZapStats.timeSavedDefaultsKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(TimeInterval(3 * 3600 + 25 * 60), forKey: key)

        let controller = StatsViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()

        let table = try XCTUnwrap(controller.statsTable)
        // The breakdown is second to last, just before the total
        let section = table.numberOfSections - 2
        try XCTSkipIf(section < 1, "The stats only load straight away when signed out")
        let cells = (0..<table.numberOfRows(inSection: section)).compactMap {
            controller.tableView(table, cellForRowAt: IndexPath(row: $0, section: section)) as? StatsCell
        }
        XCTAssertEqual(cells.suffix(2).map(\.statName.text), [L10n.statsAutoSkip, L10n.adSkippingStats])
        XCTAssertEqual(cells.last?.statValue.text, TimeInterval(3 * 3600 + 25 * 60).localizedTimeDescription)
    }

    private func ad(_ start: TimeInterval, _ end: TimeInterval) -> AdSpan {
        AdSpan(start: start, end: end, kind: .inserted, sponsor: nil)
    }
}
