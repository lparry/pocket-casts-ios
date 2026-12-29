import Foundation

/// Leaving a podcast's repeats out when its new episodes are added to Up Next automatically
extension ServerSettings {
    static func autoAddSkipsRepeatsKey(podcastUuid: String) -> String {
        "AutoAddToUpNextSkipsRepeats-\(podcastUuid)"
    }

    public static func autoAddSkipsRepeats(podcastUuid: String) -> Bool {
        UserDefaults.standard.bool(forKey: autoAddSkipsRepeatsKey(podcastUuid: podcastUuid))
    }

    public static func setAutoAddSkipsRepeats(_ skipsRepeats: Bool, podcastUuid: String) {
        UserDefaults.standard.set(skipsRepeats, forKey: autoAddSkipsRepeatsKey(podcastUuid: podcastUuid))
    }
}
