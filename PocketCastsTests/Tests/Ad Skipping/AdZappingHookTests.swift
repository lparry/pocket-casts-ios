import Foundation
import PocketCastsDataModel
import XCTest
@testable import podcasts

/// Ad Zapping lives in its own folder and is wired into the rest of the app by a few lines in trunk's files. A rebase can
/// drop or move one of those lines without anything failing to build, so these check each one is still in place, and
/// say what stops working and where the line goes when one isn't.
///
/// They read the app's source, so they only run where the source is, like the simulator on the Mac that built them.
final class AdZappingHookTests: XCTestCase {
    private struct Hook {
        let file: String
        /// The function it has to be inside, or nil for anywhere in the file
        let function: String?
        let code: String
        /// What the listener loses without it
        let breaks: String
    }

    private static let hooks: [Hook] = [
        Hook(file: "podcasts/PlaybackManager.swift", function: "func progressTimerFired()", code: "AdZapPlayback.shared.progressTicked()",
             breaks: "Ads aren't zapped during playback"),
        Hook(file: "podcasts/PlaybackManager.swift", function: "func playerDidFinishPreparing()", code: "AdZapPlayback.shared.playerReady()",
             breaks: "A short ident at the very start plays before it's zapped"),
        Hook(file: "podcasts/PlaybackManager.swift", function: "func skipBack(amount: TimeInterval)", code: "AdZapPlayback.shared.skippedBack(from: currPos, to: backTime)",
             breaks: "Skipping back into a zapped ad doesn't un-zap it"),
        Hook(file: "podcasts/PlaybackManager.swift", function: "func skipForward(amount: TimeInterval)", code: "if AdZapPlayback.shared.skipForwardToEndOfAdBreak() { return }",
             breaks: "Skipping forward in an ad that's playing doesn't jump to the end of the break"),
        Hook(file: "podcasts/AppDelegate.swift", function: nil, code: "AdSkippingManager.shared.setup()",
             breaks: "Downloads aren't scanned for ads, and scanning in the background never runs"),
        Hook(file: "podcasts/PlayerCell.swift", function: "func contentDidLoad()", code: "adActivityIndicator = AdActivityIndicatorView(beside: downloadedIndicator, spinner: downloadingIndicator)",
             breaks: "Up Next rows don't show when an episode is being transcribed or having its ads found"),
        Hook(file: "podcasts/PlayerCell.swift", function: "func populateFrom(episode: BaseEpisode)", code: "adActivityIndicator?.episodeUuid = episode.uuid",
             breaks: "Up Next rows show another episode's scan, or none"),
        Hook(file: "podcasts/PlayerCell.swift", function: "func updateDownloadStatus()", code: "adActivityIndicator?.update(isDownloaded:",
             breaks: "Up Next rows don't show scan progress, or keep showing it once it's done"),
        Hook(file: "podcasts/UpNextNowPlayingCell.swift", function: "func contentDidLoad()", code: "adActivityIndicator = AdActivityIndicatorView(beside: downloadedIndicator, spinner: downloadingIndicator)",
             breaks: "The Now Playing row in Up Next doesn't show scan progress or a coloured tick"),
        Hook(file: "podcasts/UpNextNowPlayingCell.swift", function: "func populateFrom(episode: BaseEpisode)", code: "adActivityIndicator?.episodeUuid = episode.uuid",
             breaks: "The Now Playing row in Up Next shows another episode's scan, or none"),
        Hook(file: "podcasts/UpNextNowPlayingCell.swift", function: "func updateDownloadStatus()", code: "adActivityIndicator?.update(isDownloaded:",
             breaks: "The Now Playing row in Up Next doesn't show scan progress or a coloured tick"),
        Hook(file: "podcasts/Episode/EpisodeDetailViewController.swift", function: nil, code: "lazy var adZappingController: UIViewController? = makeAdZappingController()",
             breaks: "Episode details has no Ad Zapping tab"),
        Hook(file: "podcasts/Episode/EpisodeDetailViewController.swift", function: "func addBookmarksTabIfNeeded()", code: "addAdZappingPage(topPadding:",
             breaks: "Episode details has an Ad Zapping tab button with no page behind it"),
        Hook(file: "podcasts/Episode/EpisodeDetailViewController.swift", function: "func addTabs()", code: "+ adZappingTabs",
             breaks: "Episode details has an Ad Zapping page but no tab button for it"),
        Hook(file: "podcasts/Episode/EpisodeDetailViewController.swift", function: "func viewDidAppear(_ animated: Bool)", code: "adZappingController?.view.isHidden = false",
             breaks: "Episode details' Ad Zapping page stays blank"),
        Hook(file: "podcasts/PlayerContainerViewController+LargeScreen.swift", function: "func largeScreenContentMargin(of tab: PlayerTabs)", code: "case .adZapping: nil",
             breaks: "The app doesn't build: the large screen player's tab switch doesn't cover the Ad Zapping tab"),
        Hook(file: "podcasts/PlayerContainerViewController+LargeScreen.swift", function: "func updateLargeScreenTabs(force: Bool)", code: "tabs.append((.adZapping, adZappingItem))",
             breaks: "The new Now Playing layout (iOS 27.1 and later) has no Ad Zapping tab"),
        Hook(file: "podcasts/PlayerContainerViewController+LargeScreen.swift", function: "func removeLargeScreenTabPages()", code: "adZappingItem.removeFromLargeScreenTabs()",
             breaks: "The new Now Playing layout's Ad Zapping tab is laid out wrong, or twice, after the episode or layout changes"),
        Hook(file: "podcasts/PlayerContainerViewController+Update.swift", function: nil, code: "tabsView.tabs += [.adZapping]",
             breaks: "The full screen player has no Ad Zapping tab"),
        Hook(file: "podcasts/PlayerContainerViewController+Update.swift", function: "func updateAvailableTabs()", code: "let shouldShowAdZapping = true",
             breaks: "The full screen player hides its Ad Zapping tab for streamed episodes, so there's nowhere to see why one wasn't scanned"),
        Hook(file: "podcasts/SettingsViewController.swift", function: nil, code: "[.adSkipping],",
             breaks: "Settings has no Ad Zapping row, so there's nowhere to enter an OpenRouter key"),
        Hook(file: "podcasts/ProfileViewController.swift", function: "func refreshTableData()", code: "data[0].insert(.adScanning",
             breaks: "The Profile tab has no Ad Zapping list"),
        Hook(file: "podcasts/StatsViewController.swift", function: "func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int)", code: "return 4 + StatsCell.adZappingRowCount",
             breaks: "The Stats screen has no row for the time saved by Ad Zapping"),
        Hook(file: "podcasts/StatsViewController.swift", function: "func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)", code: "if indexPath.row == 4 { return castCell.showingAdZappingTime() }",
             breaks: "The Stats screen's row for the time saved by Ad Zapping is blank"),
        Hook(file: "podcasts/Podcasts/Podcast Page/Podcast Settings/PodcastSettingsViewController+Table.swift", function: nil, code: "data[playbackSection].append(contentsOf: [.transcribeEpisodes, .findAds])",
             breaks: "A podcast's settings have no switches to turn transcribing or finding ads off for it"),
        Hook(file: "podcasts/Podcasts/Podcast Page/Podcast Settings/PodcastSettingsViewController+Table.swift", function: "func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)", code: "return adZappingCell(for: row, at: indexPath)",
             breaks: "A podcast's settings don't show the Transcribe Episodes and Find Ads switches"),
        Hook(file: "AGENTS.md", function: nil, code: "@docs/ad-zapping.md",
             breaks: "Coding agents aren't told to keep Ad Zapping separate from trunk")
    ]

    func testEveryHookIsInPlace() throws {
        var missing: [String] = []
        for hook in Self.hooks {
            let source = try Self.source(hook.file)
            var place = source
            if let function = hook.function {
                guard let body = Self.body(of: function, in: source) else {
                    missing.append("\(hook.breaks): \(hook.file) no longer has `\(function)`, which calls `\(hook.code)`. Find where that work happens now and call it there.")
                    continue
                }
                place = body
            }
            if !place.contains(hook.code) {
                let location = hook.function.map { "in `\($0)` " } ?? ""
                missing.append("\(hook.breaks): add `\(hook.code)` back \(location)in \(hook.file).")
            }
        }
        XCTAssertTrue(missing.isEmpty, "\n" + missing.joined(separator: "\n"))
    }

    func testSkipBackUnzapsBeforeItSeeks() throws {
        // A missing hook is reported by testEveryHookIsInPlace
        guard let body = try Self.body(of: "func skipBack(amount: TimeInterval)", in: Self.source("podcasts/PlaybackManager.swift")),
              let hook = body.range(of: "AdZapPlayback.shared.skippedBack"), let seek = body.range(of: "seekTo(") else { return }
        XCTAssertLessThan(hook.lowerBound, seek.lowerBound, "Skipping back into a zapped ad doesn't un-zap it in time: in PlaybackManager.skipBack(amount:), call AdZapPlayback.shared.skippedBack(from:to:) before it seeks.")
    }

    func testSkipForwardChecksForAnAdBeforeTheUsualSkip() throws {
        guard let body = try Self.body(of: "func skipForward(amount: TimeInterval)", in: Self.source("podcasts/PlaybackManager.swift")),
              let hook = body.range(of: "AdZapPlayback.shared.skipForwardToEndOfAdBreak()"), let seek = body.range(of: "seekTo(") else { return }
        XCTAssertLessThan(hook.lowerBound, seek.lowerBound, "Skip forward in an ad skips the usual amount: in PlaybackManager.skipForward(amount:), check AdZapPlayback.shared.skipForwardToEndOfAdBreak() before the usual seek.")
    }

    func testBackgroundScanningIsAllowed() throws {
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        XCTAssertTrue(identifiers.contains(AdSkippingManager.backgroundTaskIdentifier), "Scanning never continues in the background while charging: add \(AdSkippingManager.backgroundTaskIdentifier) to BGTaskSchedulerPermittedIdentifiers in podcasts/podcasts-Info.plist.")
    }

    func testTheAdSkippingFolderIsInTheApp() {
        XCTAssertNotNil(Bundle.main.url(forResource: "AdZapping", withExtension: "strings"), "The Ad Skipping folder's files aren't in the app: check podcasts.xcodeproj still lists the \"Ad Skipping\" folder in the podcasts target's fileSystemSynchronizedGroups.")
    }

    // MARK: - Strings

    func testEveryStringHasAnAccessor() throws {
        let table = try Self.keys(inStrings: Self.source("podcasts/Ad Skipping/AdZapping.strings"))
        let accessors = try Self.source("podcasts/Ad Skipping/AdZapping+L10n.swift")
        let used = Set(accessors.matches(of: /adZappingTr\("([^"]+)"/).map { String($0.1) })

        XCTAssertEqual(table.subtracting(used), [], "These strings in AdZapping.strings have no accessor: add one for each to AdZapping+L10n.swift, like the others there.")
        XCTAssertEqual(used.subtracting(table), [], "These accessors in AdZapping+L10n.swift have no string: add each to AdZapping.strings.")
    }

    func testNoAdZappingStringIsAlsoInLocalizable() throws {
        let ours = try Self.keys(inStrings: Self.source("podcasts/Ad Skipping/AdZapping.strings"))
        let trunk = try Self.keys(inStrings: Self.source("podcasts/en.lproj/Localizable.strings"))
        XCTAssertEqual(ours.intersection(trunk), [], "These keys are in both AdZapping.strings and Localizable.strings, so L10n has two accessors for each and won't build, or one hides the other: rename ours.")
    }

    // MARK: - Trunk behaviour Ad Zapping relies on

    @MainActor
    func testFindsEpisodesThatAreDownloading() {
        let dataManager = DataManager.newTestDataManager()
        let downloading = Episode()
        downloading.uuid = "downloading"
        downloading.podcastUuid = "podcast"
        downloading.episodeStatus = DownloadStatus.downloading.rawValue
        dataManager.save(episode: downloading)
        let queued = Episode()
        queued.uuid = "queued"
        queued.podcastUuid = "podcast"
        queued.episodeStatus = DownloadStatus.queued.rawValue
        dataManager.save(episode: queued)

        let manager = AdSkippingManager(store: AdSpanStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)), dataManager: dataManager)

        XCTAssertEqual(manager.downloadingEpisodes().map(\.uuid), ["downloading"], "The Ad Zapping list doesn't show downloading episodes: the query in AdSkippingManager.downloadingEpisodes() no longer matches how the database stores a download in progress.")
    }

    func testEpisodeDetailsCanShowAThirdTab() {
        let viewModel = EpisodeTabsViewModel(tabs: [.init(title: "Details"), .init(title: "Bookmarks"), .init(title: L10n.adSkippingTitle)])

        viewModel.selectTabIndex(2)

        XCTAssertEqual(viewModel.selectedIndex, 2, "Episode details can't switch to its Ad Zapping tab: EpisodeTabsViewModel no longer selects a third tab.")
    }

    func testThePlayerHasAnAdZappingTab() {
        XCTAssertEqual(PlayerTabs.adZapping.description, L10n.adSkippingTitle, "The full screen player's Ad Zapping tab has no title.")
    }

    // MARK: - Reading the source

    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Ad Skipping
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PocketCastsTests
        .deletingLastPathComponent()

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: repository.appendingPathComponent(path), encoding: .utf8)
    }

    /// The body of the first function whose declaration contains `signature`, from its opening brace to its closing one
    static func body(of signature: String, in source: String) -> String? {
        guard let declaration = source.range(of: signature), let open = source[declaration.upperBound...].firstIndex(of: "{") else { return nil }

        var depth = 0
        var index = open
        while index < source.endIndex {
            switch source[index] {
            case "{":
                depth += 1
            case "}":
                depth -= 1
                if depth == 0 {
                    return String(source[open...index])
                }
            default:
                break
            }
            index = source.index(after: index)
        }
        return nil
    }

    private static func keys(inStrings source: String) -> Set<String> {
        Set(source.matches(of: /^"([^"]+)"\s*=/.anchorsMatchLineEndings()).map { String($0.1) })
    }
}
