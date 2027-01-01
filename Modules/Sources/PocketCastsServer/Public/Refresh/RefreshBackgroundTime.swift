import Foundation
import PocketCastsUtils

/// Asks the system to keep the app running while a refresh finishes. A background refresh tells the system that it's done
/// before new episodes are added to Up Next, and the app could be suspended while they're still being checked for repeats.
final class RefreshBackgroundTime: Sendable {
    private let ended = DispatchSemaphore(value: 0)

    init() {
        // The activity lasts for as long as its block runs
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Finishing the refresh") { [ended] isExpired in
            if isExpired {
                FileLog.shared.addMessage("Refresh - No more time to finish in the background")
                ended.signal()
            } else {
                ended.wait()
            }
        }
    }

    func end() {
        ended.signal()
    }
}
