import CloudKit
import Foundation

/// Where `ShowNotesArchive` keeps a copy of its files, which survives deleting the app and is shared between the listener's devices.
/// A file's version is a random name, new for each upload.
protocol ShowNotesCloud: Sendable {
    /// Identifies whose files these are, `nil` when there's no account to keep them in
    func account() async throws -> String?
    /// The latest versions of the files that changed since the token, by podcast uuid
    func changes(since token: Data?) async throws -> (versions: [String: String], token: Data)
    func download(podcastUuid: String) async throws -> Data
    func upload(_ file: Data, version: String, podcastUuid: String) async throws
}

/// The files that were synced before are gone, or the token is too old, so everything needs to be compared again
struct ShowNotesCloudWasReset: Error {}

/// The listener's private iCloud database, with a record for each podcast that's named after its uuid
struct ICloudShowNotes: ShowNotesCloud {
    private static let recordType = "PodcastShowNotes"
    private static let versionKey = "version"
    private static let fileKey = "file"

    let containerIdentifier: String

    private let zoneID = CKRecordZone.ID(zoneName: "ShowNotes")

    init(containerIdentifier: String) {
        self.containerIdentifier = containerIdentifier
    }

    // Creating a container crashes in an app without the iCloud entitlement, so this waits until it's needed
    private var container: CKContainer { CKContainer(identifier: containerIdentifier) }
    private var database: CKDatabase { container.privateCloudDatabase }

    func account() async throws -> String? {
        guard try await container.accountStatus() == .available else { return nil }

        return try await container.userRecordID().recordName
    }

    func changes(since token: Data?) async throws -> (versions: [String: String], token: Data) {
        if token == nil {
            _ = try await database.save(CKRecordZone(zoneID: zoneID))
        }

        var latest = try token.flatMap { try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        var versions: [String: String] = [:]
        var moreComing = true
        while moreComing {
            do {
                let changes = try await database.recordZoneChanges(inZoneWith: zoneID, since: latest, desiredKeys: [Self.versionKey])
                for (id, result) in changes.modificationResultsByID {
                    versions[id.recordName] = try result.get().record[Self.versionKey] as? String
                }
                latest = changes.changeToken
                moreComing = changes.moreComing
            } catch let error as CKError where [.changeTokenExpired, .zoneNotFound, .userDeletedZone].contains(error.code) {
                throw ShowNotesCloudWasReset()
            }
        }
        guard let latest else { throw ShowNotesCloudWasReset() }

        return (versions, try NSKeyedArchiver.archivedData(withRootObject: latest, requiringSecureCoding: true))
    }

    func download(podcastUuid: String) async throws -> Data {
        let record = try await database.record(for: recordID(podcastUuid))
        guard let url = (record[Self.fileKey] as? CKAsset)?.fileURL else { throw CocoaError(.fileReadNoSuchFile) }

        return try Data(contentsOf: url)
    }

    func upload(_ file: Data, version: String, podcastUuid: String) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "show-notes-\(version).json")
        try file.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let record = CKRecord(recordType: Self.recordType, recordID: recordID(podcastUuid))
        record[Self.versionKey] = version
        record[Self.fileKey] = CKAsset(fileURL: url)
        // If another device just uploaded this podcast too, it finds this version next time and adds what's missing
        let results = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .changedKeys)
        _ = try results.saveResults[record.recordID]?.get()
    }

    private func recordID(_ podcastUuid: String) -> CKRecord.ID {
        CKRecord.ID(recordName: podcastUuid, zoneID: zoneID)
    }
}
