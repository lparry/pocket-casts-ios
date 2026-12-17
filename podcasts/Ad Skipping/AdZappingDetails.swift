import PocketCastsDataModel
import PocketCastsUtils
import SwiftUI

/// What Ad Zapping found in one episode: which model found its ads and how long that took, a button to scan it, one to
/// open its transcript, any errors its scans hit, and each ad with what was said in it. Shown behind an episode's chevron on the Ad Zapping screen, in the player's Ad Zapping
/// tab, and in an episode's details. An episode archived or deleted in the last day still shows what was found, but
/// can't be scanned or played from here, since its ads' times were for the download, and neither can one that's still
/// downloading.
///
/// Each part is its own view, so in a `List` each becomes a row, and in a `VStack` they stack up.
struct AdZappingDetails: View {
    let episode: BaseEpisode
    /// The player shows how the scan went here, while the Ad Zapping screen shows it beside the episode
    var showsStatus = false

    @ObservedObject private var manager = AdSkippingManager.shared

    /// The words of each ad, read once the details are showing
    @State private var transcripts: TranscriptState = .loading

    @State private var isShowingTranscript = false

    private enum TranscriptState {
        case loading
        case loaded([AdSpan: AdTranscriptExcerpt])
        case missing
    }

    var body: some View {
        let analysis = manager.viewableAnalysis(for: episode)
        let isDownloaded = episode.downloaded(pathFinder: DownloadManager.shared)

        if showsStatus {
            Text(Self.status(for: episode, analysis: analysis, manager: manager))
                .font(.subheadline)
        }

        if let analysis {
            Text(Self.detailsDescription(analysis))
                .font(.caption)
                .foregroundStyle(.secondary)
                // A rescan changes the ads, so their words are read again
                .task(id: analysis.analyzedAt) {
                    await loadTranscripts(for: analysis)
                }
        }

        let errors = manager.scanErrors(for: episode)

        if isDownloaded, manager.isFindingAds(episode), !Self.isInProgress(episode, manager: manager) {
            Button(analysis == nil && errors.isEmpty ? L10n.adSkippingScan : L10n.adSkippingRescan) {
                manager.enqueue(episode.uuid, force: true, first: true, requested: true)
            }
            .buttonStyle(.borderless)
        } else if isDownloaded, manager.isTranscribing(episode), !manager.hasViewableTranscript(for: episode), !Self.isInProgress(episode, manager: manager) {
            Button(L10n.adSkippingTranscribe) {
                manager.enqueue(episode.uuid, force: true, first: true, requested: true)
            }
            .buttonStyle(.borderless)
        }

        if manager.hasViewableTranscript(for: episode) {
            Button(L10n.adZappingTranscript) {
                isShowingTranscript = true
            }
            .buttonStyle(.borderless)
            .sheet(isPresented: $isShowingTranscript) {
                AdZappingTranscriptView(episode: episode)
            }
            .loadsNameMentions(for: episode)
        }

        if !errors.isEmpty {
            errorList(errors)
        }

        if let analysis {
            ForEach(analysis.spans, id: \.self) { span in
                adRow(span, canPlay: isDownloaded)
            }
        }

        NameMentionsSection(episode: episode)
    }

    /// Newest first, each with the step it happened in and when
    private func errorList(_ errors: [AdScanError]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.adZappingErrorsHeader)
                .font(.subheadline.weight(.semibold))

            ForEach(Array(errors.enumerated().reversed()), id: \.offset) { _, error in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.errorDescription(error))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(error.message)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func adRow(_ span: AdSpan, canPlay: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading) {
                    Text(L10n.adSkippingSpanRange(Self.format(span.start), Self.format(span.end)))
                        .monospacedDigit()
                    Text([span.kind.displayName, span.sponsor].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if canPlay {
                    Button {
                        manager.play(span, in: episode)
                    } label: {
                        Image(systemName: "play.circle")
                            .imageScale(.large)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L10n.adScanningPlayAd)
                }
            }

            adTranscript(span)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func adTranscript(_ span: AdSpan) -> some View {
        switch transcripts {
        case .loaded(let excerpts):
            if let excerpt = excerpts[span], !excerpt.ad.isEmpty {
                AdTranscriptText(excerpt: excerpt)
            } else {
                Text(L10n.adScanningTranscriptEmpty)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .missing:
            Text(L10n.adScanningTranscriptMissing)
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .loading:
            ProgressView()
                .controlSize(.small)
        }
    }

    private func loadTranscripts(for analysis: EpisodeAdAnalysis) async {
        transcripts = .loading
        let excerpts = await manager.adTranscripts(for: analysis)
        guard !Task.isCancelled else { return }
        transcripts = excerpts.map(TranscriptState.loaded) ?? .missing
    }

    // MARK: - Descriptions

    /// How the episode's scan went, like how many ads were found, or how far through transcribing it is
    /// `isDownloaded` is read from the episode unless it's given.
    @MainActor
    static func status(for episode: BaseEpisode, analysis: EpisodeAdAnalysis?, manager: AdSkippingManager, isDownloaded: Bool? = nil) -> String {
        guard manager.isEnabled else { return L10n.adSkippingStatusOff }
        guard manager.isTranscribing(episode) else { return L10n.adSkippingStatusOffForPodcast }

        if episode.downloading() {
            guard let progress = DownloadManager.shared.progressManager.progress(forEpisodeUuid: episode.uuid)?.percentageProgress(), progress > 0 else {
                return L10n.adSkippingStatusDownloading
            }
            return L10n.adSkippingStatusDownloadingProgress((progress / 100).localized(.percent))
        }

        let isDownloaded = isDownloaded ?? episode.downloaded(pathFinder: DownloadManager.shared)

        switch manager.statuses[episode.uuid] {
        case .some(.finished), .none:
            // Ads are only found in downloads, so one that isn't, with nothing kept from an earlier download, has nothing to show
            if !isDownloaded, analysis == nil, !manager.hasViewableTranscript(for: episode), manager.scanFailure(for: episode) == nil {
                return L10n.adSkippingStatusNotDownloaded
            }

            if !manager.isFindingAds(episode) {
                if manager.hasViewableTranscript(for: episode) {
                    return L10n.adSkippingStatusTranscribed
                }
                if let failure = manager.scanFailure(for: episode) {
                    return L10n.adSkippingStatusFailed(failure.message)
                }
                return L10n.adSkippingStatusNotTranscribed
            }

            guard let analysis else {
                if let failure = manager.scanFailure(for: episode) {
                    return L10n.adSkippingStatusFailed(failure.message)
                }
                return L10n.adSkippingStatusNotScanned
            }

            let adTime = analysis.spans.reduce(0) { $0 + $1.duration }
            if analysis.isSuspect {
                return L10n.adSkippingStatusSuspect(analysis.spans.count.localized(), format(adTime))
            }
            return L10n.adSkippingSummary(analysis.spans.count.localized(), format(adTime))
        case .some(let status):
            return status.description
        }
    }

    @MainActor
    static func isInProgress(_ episode: BaseEpisode, manager: AdSkippingManager) -> Bool {
        switch manager.statuses[episode.uuid] {
        case .queued, .transcribing, .classifying:
            true
        default:
            false
        }
    }

    /// Which step it happened in, when, and how many times in a row, like Finding ads · 5 minutes ago · 3 times
    static func errorDescription(_ error: AdScanError, now: Date = Date()) -> String {
        let step = switch error.step {
        case .transcribing: L10n.adZappingErrorStepTranscribing
        case .findingAds: L10n.adZappingErrorStepFindingAds
        case .earlyScan: L10n.adZappingErrorStepEarlyScan
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        let when = formatter.localizedString(for: error.lastAt, relativeTo: now)
        let repeated = error.count > 1 ? L10n.adZappingErrorRepeated(error.count.localized()) : nil
        return [step, when, repeated].compactMap { $0 }.joined(separator: " · ")
    }

    private static func detailsDescription(_ analysis: EpisodeAdAnalysis) -> String {
        let foundBy = L10n.adScanningFoundBy(AdSkippingSettingsView.modelName(forClassifier: analysis.classifier))
        guard let timings = analysis.timings else { return foundBy }
        return foundBy + "\n" + timingsDescription(timings)
    }

    private static func timingsDescription(_ timings: AdScanTimings) -> String {
        let transcription = if let transcription = timings.transcription, let speed = timings.transcriptionSpeed {
            L10n.adScanningTimingsTranscribed(format(timings.audioDuration ?? 0), formatTimeTaken(transcription), speed.localized())
        } else {
            L10n.adScanningTimingsReused
        }
        let steps = L10n.adScanningTimingsSteps(formatTimeTaken(timings.firstPass), formatTimeTaken(timings.edgePass), formatTimeTaken(timings.audioSnapping))

        let snapping: String? = if timings.audioUnreadable == true {
            L10n.adScanningTimingsAudioUnreadable
        } else if let snappedEdges = timings.snappedEdges, let edgeCount = timings.edgeCount, edgeCount > 0 {
            L10n.adScanningTimingsSnappedEdges(snappedEdges.localized(), edgeCount.localized())
        } else {
            nil
        }

        return ([transcription, steps] + [snapping].compactMap { $0 }).joined(separator: "\n")
    }

    /// How long a step took. Some take well under a second, which would round to 0:00 as a play time, so those are
    /// shown in seconds, like 0.4s.
    static func formatTimeTaken(_ time: TimeInterval) -> String {
        guard time < 60 else { return TimeFormatter.shared.playTimeFormat(time: time) }
        return Measurement(value: time, unit: UnitDuration.seconds)
            .formatted(.measurement(width: .narrow, numberFormatStyle: .number.precision(.fractionLength(time < 10 ? 1 : 0))))
    }

    private static func format(_ time: TimeInterval) -> String {
        TimeFormatter.shared.playTimeFormat(time: time)
    }
}

/// An ad's words, with what was said either side of it dimmed, so it's clear where its edges were placed
private struct AdTranscriptText: View {
    let excerpt: AdTranscriptExcerpt

    @State private var isExpanded = false

    /// Longer ads start out cut down to a few lines
    private static let collapsedLineLimit = 4
    private static let collapsibleLength = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.footnote)
                .lineLimit(isExpanded ? nil : Self.collapsedLineLimit)

            if excerpt.ad.count > Self.collapsibleLength {
                Button(isExpanded ? L10n.adScanningShowLess : L10n.adScanningShowMore) {
                    isExpanded.toggle()
                }
                .font(.footnote)
                .buttonStyle(.borderless)
            }
        }
    }

    private var text: AttributedString {
        var before = AttributedString(excerpt.before.isEmpty ? "" : "…" + excerpt.before + " ")
        before.foregroundColor = .secondary
        var after = AttributedString(excerpt.after.isEmpty ? "" : " " + excerpt.after + "…")
        after.foregroundColor = .secondary
        return before + AttributedString(excerpt.ad) + after
    }
}
