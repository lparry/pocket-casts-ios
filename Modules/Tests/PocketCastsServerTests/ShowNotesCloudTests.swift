@testable import PocketCastsServer
import XCTest

final class ShowNotesCloudTests: XCTestCase {
    private let podcastUuid = "podcast"
    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    func testANewInstallGetsTheShowNotesBack() async {
        let cloud = FakeCloud()
        let phone = archive(cloud)
        _ = await phone.add(showNotes(["old": "Old notes"]), podcastUuid: podcastUuid)
        await phone.sync()

        let newInstall = archive(cloud)
        await newInstall.sync()

        await assertEpisodes(newInstall, ["old": "Old notes"])
        let uploads = await cloud.uploads
        XCTAssertEqual(uploads, 1, "What was just downloaded doesn't need to be uploaded")
    }

    func testOnlyChangesAreSynced() async {
        let cloud = FakeCloud()
        let phone = archive(cloud)
        _ = await phone.add(showNotes(["a": "A"]), podcastUuid: podcastUuid)
        await phone.sync()
        _ = await phone.add(showNotes(["a": "A"]), podcastUuid: podcastUuid)
        await phone.sync()
        var uploads = await cloud.uploads
        XCTAssertEqual(uploads, 1)

        _ = await phone.add(showNotes(["b": "B"]), podcastUuid: podcastUuid)
        await phone.sync()
        uploads = await cloud.uploads
        let downloads = await cloud.downloads
        XCTAssertEqual(uploads, 2)
        XCTAssertEqual(downloads, 0, "A device doesn't download what it uploaded")
    }

    func testTwoDevicesEndUpWithTheSame() async {
        let cloud = FakeCloud()
        let phone = archive(cloud), tablet = archive(cloud)
        _ = await phone.add(showNotes(["phone": "P", "both": "Phone's text"]), podcastUuid: podcastUuid)
        _ = await tablet.add(showNotes(["tablet": "T", "both": "Tablet's text"]), podcastUuid: podcastUuid)

        for archive in [phone, tablet, phone] { await archive.sync() }
        let uploads = await cloud.uploads
        for archive in [tablet, phone, tablet, phone] { await archive.sync() }

        let expected = ["phone": "P", "tablet": "T", "both": "Phone's text"]
        await assertEpisodes(phone, expected)
        await assertEpisodes(tablet, expected)
        let laterUploads = await cloud.uploads
        XCTAssertEqual(laterUploads, uploads, "They don't keep replacing each other's")
    }

    func testAFailedSyncIsTriedAgain() async {
        let cloud = FakeCloud()
        let phone = archive(cloud), tablet = archive(cloud)
        _ = await phone.add(showNotes(["a": "A"]), podcastUuid: podcastUuid)
        await cloud.set(isFailing: true)
        await phone.sync()
        await cloud.set(isFailing: false)
        await phone.sync()
        let uploads = await cloud.uploads
        XCTAssertEqual(uploads, 1)

        await cloud.set(isFailing: true)
        await tablet.sync()
        await cloud.set(isFailing: false)
        await tablet.sync()
        await assertEpisodes(tablet, ["a": "A"])
    }

    func testEverythingIsUploadedAgainAfterAResetOrToAnotherAccount() async {
        let cloud = FakeCloud()
        let phone = archive(cloud)
        _ = await phone.add(showNotes(["a": "A"]), podcastUuid: podcastUuid)
        await phone.sync()

        await cloud.reset(account: "me")
        await phone.sync()
        var files = await cloud.fileCount
        XCTAssertEqual(files, 1)

        await cloud.reset(account: "someone else")
        await phone.sync()
        files = await cloud.fileCount
        XCTAssertEqual(files, 1)
    }

    func testNothingHappensWithoutAnAccount() async {
        let cloud = FakeCloud()
        await cloud.reset(account: nil)
        let phone = archive(cloud)
        _ = await phone.add(showNotes(["a": "A"]), podcastUuid: podcastUuid)
        await phone.sync()

        let files = await cloud.fileCount
        XCTAssertEqual(files, 0)
        await assertEpisodes(phone, ["a": "A"])
    }

    // MARK: - Helpers

    private func archive(_ cloud: FakeCloud) -> ShowNotesArchive {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        folders.append(folder)
        return ShowNotesArchive(folder: folder, cloud: cloud)
    }

    private func showNotes(_ texts: [String: String]) -> PodcastShowNotes {
        PodcastShowNotes(episodes: texts.mapValues { EpisodeShowNotes(title: "Title", released: nil, text: $0) })
    }

    private func assertEpisodes(_ archive: ShowNotesArchive, _ expected: [String: String], line: UInt = #line) async {
        let saved = await archive.showNotes(podcastUuid: podcastUuid)
        XCTAssertEqual(saved?.episodes.mapValues(\.text), expected, line: line)
    }
}

private actor FakeCloud: ShowNotesCloud {
    private var currentAccount: String? = "me"
    private var isFailing = false
    private var files: [String: (file: Data, version: String)] = [:]
    /// A token is the number of changes that were seen
    private var changes: [String] = []
    private var generation = 0
    private(set) var uploads = 0
    private(set) var downloads = 0

    var fileCount: Int { files.count }

    func set(isFailing: Bool) { self.isFailing = isFailing }

    func reset(account: String?) {
        currentAccount = account
        files = [:]
        changes = []
        generation += 1
    }

    func account() -> String? { currentAccount }

    func changes(since token: Data?) throws -> (versions: [String: String], token: Data) {
        let seen = try token.map { try JSONDecoder().decode([Int].self, from: $0) } ?? [generation, 0]
        guard seen[0] == generation else { throw ShowNotesCloudWasReset() }

        let versions = Set(changes.dropFirst(seen[1])).reduce(into: [:]) { $0[$1] = files[$1]?.version }
        return (versions, try JSONEncoder().encode([generation, changes.count]))
    }

    func download(podcastUuid: String) throws -> Data {
        guard !isFailing, let file = files[podcastUuid]?.file else { throw URLError(.notConnectedToInternet) }

        downloads += 1
        return file
    }

    func upload(_ file: Data, version: String, podcastUuid: String) throws {
        guard !isFailing else { throw URLError(.notConnectedToInternet) }

        uploads += 1
        files[podcastUuid] = (file, version)
        changes.append(podcastUuid)
    }
}
