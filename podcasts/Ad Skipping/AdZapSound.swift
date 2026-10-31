import AVFoundation
import PocketCastsUtils

/// Plays the sound of an ad being zapped: a squeaky snatch of sped-up, made-up talking, like a cartoon fast-forwarding a
/// tape. It's picked at random from a few takes, so it isn't the same every time, and a zap at the very start or end of an
/// episode, like an ident or the credits, gets a shorter one.
final class AdZapSoundPlayer {
    static let shared = AdZapSoundPlayer()

    /// `ad-zap-squeaky.wav`, then `ad-zap-squeaky-2.wav` and so on
    static var takes: [URL] {
        [Bundle.main.url(forResource: "ad-zap-squeaky", withExtension: "wav")].compactMap { $0 } + numberedTakes(named: "ad-zap-squeaky-", from: 2)
    }

    /// `ad-zap-squeaky-short-1.wav` on
    static var shortTakes: [URL] {
        numberedTakes(named: "ad-zap-squeaky-short-", from: 1)
    }

    private var players: [URL: AVAudioPlayer] = [:]

    /// Plays a take picked at random, a short one when `short`
    func play(short: Bool) {
        guard let url = (short ? Self.shortTakes : Self.takes).randomElement() else {
            FileLog.shared.addMessage("AdSkipping: the zap sounds are missing from the bundle")
            return
        }
        guard let player = player(for: url) else { return }

        player.currentTime = 0
        player.play()
    }

    private static func numberedTakes(named prefix: String, from first: Int) -> [URL] {
        var urls: [URL] = []
        while let url = Bundle.main.url(forResource: "\(prefix)\(first + urls.count)", withExtension: "wav") {
            urls.append(url)
        }
        return urls
    }

    private func player(for url: URL) -> AVAudioPlayer? {
        if let player = players[url] {
            return player
        }

        do {
            let player = try AVAudioPlayer(contentsOf: url)
            // Like the bookmark tone, at half volume so it's noticeable over the episode without being loud
            player.volume = 0.5
            player.prepareToPlay()
            players[url] = player
            return player
        } catch {
            FileLog.shared.addMessage("AdSkipping: couldn't load the \(url.lastPathComponent) sound: \(error)")
            return nil
        }
    }
}
