import PocketCastsDataModel
import PocketCastsUtils
import SwiftUI

/// The whole transcript Ad Zapping saved for an episode, a timestamped line at a time, opened from its Ad Zapping tab.
/// This is the one made on the phone, not the publisher's transcript in trunk's Transcript tab.
struct AdZappingTranscriptView: View {
    let episode: BaseEpisode

    struct Line: Equatable, Identifiable {
        let id: Int
        /// When the line starts, like 12:34
        let time: String
        let text: String
    }

    private enum TranscriptState {
        case loading
        case loaded([Line])
        case missing
    }

    @Environment(\.dismiss) private var dismiss
    @State private var transcript: TranscriptState = .loading
    /// Where the names that star an episode in Up Next are, by line, so they're highlighted
    @State private var nameMentions: [Int: [Range<Int>]] = [:]

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(L10n.adZappingTranscript)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.done) {
                            dismiss()
                        }
                    }
                }
        }
        .task {
            let segments = await AdSkippingManager.shared.viewableTranscript(for: episode)
            transcript = segments.map { .loaded(Self.lines(from: $0)) } ?? .missing
            nameMentions = NameMentions.mentionRanges(in: (segments ?? []).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
        }
    }

    @ViewBuilder
    private var content: some View {
        switch transcript {
        case .loading:
            ProgressView()
        case .loaded(let lines) where !lines.isEmpty:
            List(lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(line.time)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(NameMentionRow.highlighted(line.text, ranges: nameMentions[line.id] ?? []))
                        .font(.subheadline)
                }
            }
            .listStyle(.plain)
        case .loaded:
            message(L10n.adZappingTranscriptEmpty)
        case .missing:
            message(L10n.adZappingTranscriptMissing)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
    }

    /// Each line with words in it, and when it starts
    static func lines(from segments: [TranscriptSegment]) -> [Line] {
        segments.enumerated().compactMap { index, segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Line(id: index, time: TimeFormatter.shared.playTimeFormat(time: segment.start), text: text)
        }
    }
}
