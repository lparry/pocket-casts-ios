import PocketCastsDataModel
import PocketCastsUtils
import SwiftUI

extension L10n {
    /// Header above the places in an episode's transcript that gave it a purple star in Up Next
    static var nameMentionsHeader: String { return L10n.nameMentionsTr("name_mentions_header", fallback: "Starred for") }

    private static func nameMentionsTr(_ key: String, fallback value: String) -> String {
        localizedFormat(key, "NameMentions", value)
    }
}

/// Each place the episode's transcript mentions one of the names that star it in Up Next, with the name highlighted,
/// so a wrong match is easy to spot. Shown in the episode's Ad Zapping section, after its ads, and only when there's a
/// mention. Nothing here loads them, since a view with nothing in it never runs its tasks: the Transcript button, which
/// is there whenever there's a transcript to search, does with `loadsNameMentions(for:)`.
struct NameMentionsSection: View {
    let episode: BaseEpisode

    @ObservedObject private var store = NameMentionRowsStore.shared

    var body: some View {
        if let rows = store.rows[episode.uuid], !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.nameMentionsHeader)
                    .font(.subheadline.weight(.semibold))

                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(TimeFormatter.shared.playTimeFormat(time: row.start))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(row.text)
                            .font(.footnote)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// The mentions found in each episode's transcript, for `NameMentionsSection` to show
@MainActor
final class NameMentionRowsStore: ObservableObject {
    static let shared = NameMentionRowsStore()

    @Published private(set) var rows: [String: [NameMentionRow]] = [:]

    func load(_ episode: BaseEpisode) async {
        let segments = await AdSkippingManager.shared.viewableTranscript(for: episode) ?? []
        // A long transcript takes a moment to search
        let found = await Task.detached { NameMentionRow.rows(in: segments) }.value
        guard !Task.isCancelled, rows[episode.uuid] != found else { return }
        rows[episode.uuid] = found
    }
}

extension View {
    /// Finds the mentions in the episode's transcript for its `NameMentionsSection`, and again when it's rescanned
    @MainActor
    func loadsNameMentions(for episode: BaseEpisode) -> some View {
        task(id: "\(episode.uuid)-\(AdSkippingManager.shared.analysesVersion)") {
            await NameMentionRowsStore.shared.load(episode)
        }
    }
}

/// Lines of a transcript that mention a name, with the name highlighted. Lines next to each other are one row, so a
/// name split across two lines reads as one.
struct NameMentionRow: Identifiable, Equatable {
    /// The first line's index
    let id: Int
    let start: TimeInterval
    let text: AttributedString

    static func rows(in segments: [TranscriptSegment]) -> [NameMentionRow] {
        let lines = segments.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let ranges = NameMentions.mentionRanges(in: lines)

        var groups: [[Int]] = []
        for line in ranges.keys.sorted() {
            if let last = groups.last?.last, last == line - 1 {
                groups[groups.count - 1].append(line)
            } else {
                groups.append([line])
            }
        }

        return groups.map { group in
            let text = group.map { highlighted(lines[$0], ranges: ranges[$0] ?? []) }.joined(separator: AttributedString(" "))
            return NameMentionRow(id: group[0], start: segments[group[0]].start, text: text)
        }
    }

    /// The line with the names in bold purple, like the star
    static func highlighted(_ line: String, ranges: [Range<Int>]) -> AttributedString {
        var text = AttributedString(line)
        for range in ranges {
            let lower = text.characters.index(text.startIndex, offsetBy: range.lowerBound)
            let upper = text.characters.index(text.startIndex, offsetBy: range.upperBound)
            text[lower..<upper].foregroundColor = Color.purple
            text[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }
}

private extension Sequence where Element == AttributedString {
    func joined(separator: AttributedString) -> AttributedString {
        reduce(into: AttributedString()) { result, part in
            if !result.characters.isEmpty {
                result += separator
            }
            result += part
        }
    }
}
