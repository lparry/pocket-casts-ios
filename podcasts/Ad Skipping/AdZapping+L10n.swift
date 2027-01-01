import Foundation

// The Ad Zapping strings live in their own table, AdZapping.strings, to stay out of the way of trunk's
// Localizable.strings. These accessors match what SwiftGen generates, so they're used like any other L10n string.
// Add one for each string added to AdZapping.strings.

// swiftlint:disable line_length
extension L10n {
  /// Toast shown when skipping back into or over an ad that Ad Zapping skipped, so it plays instead of being skipped again
  static var adSkippingUnzapped: String { return L10n.adZappingTr("ad_skipping_unzapped", fallback: "Ad un-zapped") }
  /// Toast shown when skipping back over several ads that Ad Zapping skipped, so they play instead of being skipped again. %1$@ is the number of ads
  static func adSkippingUnzappedPlural(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_skipping_unzapped_plural", String(describing: p1), fallback: "%1$@ ads un-zapped")
  }
  /// Toast shown when Ad Zapping automatically skips past an ad in the episode
  static var adSkippingSkipped: String { return L10n.adZappingTr("ad_skipping_skipped", fallback: "Zapped an ad") }
  /// Toast shown when playback automatically skips past several ads in a row. %1$@ is the number of ads
  static func adSkippingSkippedPlural(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_skipping_skipped_plural", String(describing: p1), fallback: "Zapped %1$@ ads")
  }
  /// Button on the skipped ad toast that goes back and plays the ad
  static var adSkippingUndo: String { return L10n.adZappingTr("ad_skipping_undo", fallback: "Undo") }
  /// Title of the settings screen and its row, and of the player tab, for the Ad Zapping feature, which finds ads and skips them automatically. Ad Zapping is the feature's name
  static var adSkippingTitle: String { return L10n.adZappingTr("ad_skipping_title", fallback: "Ad Zapping") }
  /// Explains the switch that turns Ad Zapping on and off, and that turning it off keeps everything
  static var adSkippingEnabledFooter: String { return L10n.adZappingTr("ad_skipping_enabled_footer", fallback: "When off, nothing is transcribed, scanned or zapped. Your key, transcripts and scans are kept for when it's back on.") }
  /// Header above the OpenRouter API key and model fields on the ad skipping settings screen. OpenRouter is a product name
  static var adSkippingApiKeyHeader: String { return L10n.adZappingTr("ad_skipping_api_key_header", fallback: "OpenRouter") }
  /// Placeholder for the field where the user pastes their OpenRouter API key
  static var adSkippingApiKeyPlaceholder: String { return L10n.adZappingTr("ad_skipping_api_key_placeholder", fallback: "sk-or-…") }
  /// Button that saves the OpenRouter API key the user entered
  static var adSkippingApiKeySave: String { return L10n.adZappingTr("ad_skipping_api_key_save", fallback: "Save Key") }
  /// Shown on the ad skipping settings screen once an OpenRouter API key is saved
  static var adSkippingApiKeySaved: String { return L10n.adZappingTr("ad_skipping_api_key_saved", fallback: "A key is saved on this device") }
  /// Button that deletes the saved OpenRouter API key
  static var adSkippingApiKeyRemove: String { return L10n.adZappingTr("ad_skipping_api_key_remove", fallback: "Remove Key") }
  /// Explains where the OpenRouter key is kept, what's sent to OpenRouter, and what the model field is
  static var adSkippingApiKeyFooter: String { return L10n.adZappingTr("ad_skipping_api_key_footer", fallback: "Transcripts are sent to this OpenRouter model to find the ads. The key stays in this device's keychain.") }
  /// Label for the field holding the OpenRouter model name, like anthropic/claude-sonnet-5.5
  static var adSkippingModel: String { return L10n.adZappingTr("ad_skipping_model", fallback: "Model") }
  /// Button below the model field that opens a menu of OpenRouter models to pick from, instead of typing a name
  static var adSkippingModelSuggestions: String { return L10n.adZappingTr("ad_skipping_model_suggestions", fallback: "Suggested Models") }
  /// Says which model finds the ads. %1$@ is the model, like "On device" or "OpenRouter · anthropic/claude-sonnet-5.5"
  static func adSkippingClassifierActive(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_skipping_classifier_active", String(describing: p1), fallback: "Finding ads with %1$@")
  }
  /// Explains how ad finding works and the on-device fallback
  static var adSkippingClassifierFooter: String { return L10n.adZappingTr("ad_skipping_classifier_footer", fallback: "Ad Zapping transcribes downloaded episodes on your phone, then OpenRouter finds the ads. If an OpenRouter request fails, Apple Intelligence on this device is tried instead.") }
  /// Name for finding ads with Apple Intelligence on the device
  static var adSkippingClassifierOnDevice: String { return L10n.adZappingTr("ad_skipping_classifier_on_device", fallback: "On device") }
  /// Name for finding ads with OpenRouter. %1$@ is the model, like anthropic/claude-sonnet-5.5. OpenRouter is a product name
  static func adSkippingClassifierOpenrouter(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_skipping_classifier_openrouter", String(describing: p1), fallback: "OpenRouter · %1$@")
  }
  /// Header above the list of downloaded episodes on the ad skipping settings screen
  static var adSkippingAnalysesHeader: String { return L10n.adZappingTr("ad_skipping_analyses_header", fallback: "Downloaded Episodes") }
  /// Shown on the ad skipping settings screen when nothing is downloaded
  static var adSkippingNoDownloads: String { return L10n.adZappingTr("ad_skipping_no_downloads", fallback: "Download an episode to zap its ads") }
  /// Button that scans every downloaded episode that hasn't had its ads found, including ones that failed
  static var adSkippingScanAll: String { return L10n.adZappingTr("ad_skipping_scan_all", fallback: "Scan All") }
  /// Button that finds the ads in one downloaded episode
  static var adSkippingScan: String { return L10n.adZappingTr("ad_skipping_scan", fallback: "Scan") }
  /// Button that finds the ads in a downloaded episode again
  static var adSkippingRescan: String { return L10n.adZappingTr("ad_skipping_rescan", fallback: "Rescan") }
  /// Status of a downloaded episode that hasn't had its ads found yet
  static var adSkippingStatusNotScanned: String { return L10n.adZappingTr("ad_skipping_status_not_scanned", fallback: "Not scanned") }
  /// Swipe action that deletes the ads found for an episode
  static var adSkippingForget: String { return L10n.adZappingTr("ad_skipping_forget", fallback: "Forget") }
  /// Time range of one ad. %1$@ is where it starts and %2$@ is where it ends, like 12:30
  static func adSkippingSpanRange(_ p1: Any, _ p2: Any) -> String {
    return L10n.adZappingTr("ad_skipping_span_range", String(describing: p1), String(describing: p2), fallback: "%1$@ – %2$@")
  }
  /// Summary of the ads found in an episode. %1$@ is the number of ads and %2$@ is their total length, like 3:45
  static func adSkippingSummary(_ p1: Any, _ p2: Any) -> String {
    return L10n.adZappingTr("ad_skipping_summary", String(describing: p1), String(describing: p2), fallback: "Ads: %1$@ · %2$@")
  }
  /// Status of an episode waiting to have its ads found
  static var adSkippingStatusQueued: String { return L10n.adZappingTr("ad_skipping_status_queued", fallback: "Queued") }
  /// Status while an episode is downloading, before its ads can be found
  static var adSkippingStatusDownloading: String { return L10n.adZappingTr("ad_skipping_status_downloading", fallback: "Downloading…") }
  /// Status while an episode is downloading, before its ads can be found. %1$@ is how far through it is, like 43%
  static func adSkippingStatusDownloadingProgress(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_skipping_status_downloading_progress", String(describing: p1), fallback: "Downloading… %1$@")
  }
  /// Status while an episode is being transcribed on device
  static var adSkippingStatusTranscribing: String { return L10n.adZappingTr("ad_skipping_status_transcribing", fallback: "Transcribing…") }
  /// Status while an episode is being transcribed on device. %1$@ is how far through it is, like 43%
  static func adSkippingStatusTranscribingProgress(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_skipping_status_transcribing_progress", String(describing: p1), fallback: "Transcribing… %1$@")
  }
  /// Status while an episode is being transcribed on device. %1$@ is how far through it is, like 43%, and %2$@ is roughly how long is left, like 1:20
  static func adSkippingStatusTranscribingTimeLeft(_ p1: Any, _ p2: Any) -> String {
    return L10n.adZappingTr("ad_skipping_status_transcribing_time_left", String(describing: p1), String(describing: p2), fallback: "Transcribing… %1$@ · about %2$@ left")
  }
  /// Status while a model is finding the ads in an episode's transcript
  static var adSkippingStatusClassifying: String { return L10n.adZappingTr("ad_skipping_status_classifying", fallback: "Finding ads…") }
  /// Status once the ads are found. %1$@ is the number of ads
  static func adSkippingStatusFinished(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_skipping_status_finished", String(describing: p1), fallback: "Ads found: %1$@")
  }
  /// Status when finding the ads failed. %1$@ is the error message
  static func adSkippingStatusFailed(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_skipping_status_failed", String(describing: p1), fallback: "Failed: %1$@")
  }
  /// Header above the switches for which kinds of ad Ad Zapping skips
  static var adSkippingKindsHeader: String { return L10n.adZappingTr("ad_skipping_kinds_header", fallback: "Zap") }
  /// Explains that the ad kind switches apply straight away
  static var adSkippingKindsFooter: String { return L10n.adZappingTr("ad_skipping_kinds_footer", fallback: "Ads that are already found keep their kind, so changes apply straight away.") }
  /// Kind of ad: a sponsor message read by the podcast's hosts
  static var adSkippingKindHostRead: String { return L10n.adZappingTr("ad_skipping_kind_host_read", fallback: "Sponsor reads") }
  /// Kind of ad: a produced or dynamically inserted ad
  static var adSkippingKindInserted: String { return L10n.adZappingTr("ad_skipping_kind_inserted", fallback: "Inserted ads") }
  /// Kind of ad: a trailer or promo for another podcast
  static var adSkippingKindCrossPromo: String { return L10n.adZappingTr("ad_skipping_kind_cross_promo", fallback: "Promos for other shows") }
  /// Kind of ad: the show asking for support, reviews, memberships or merch
  static var adSkippingKindSelfPromo: String { return L10n.adZappingTr("ad_skipping_kind_self_promo", fallback: "Self-promotion") }
  /// Kind of ad: a brief ident for the podcast's publisher or network, like a name and a sound effect, at the start or end of an episode
  static var adSkippingKindNetworkBranding: String { return L10n.adZappingTr("ad_skipping_kind_network_branding", fallback: "Network branding") }
  /// Kind of ad: the closing credits at the end of an episode, where a host lists who produced it, often with a request to subscribe
  static var adSkippingKindOutroCredits: String { return L10n.adZappingTr("ad_skipping_kind_outro_credits", fallback: "Outro credits") }
  /// Switch in a podcast's settings that turns on or off transcribing its downloaded episodes on the phone, which Ad Zapping needs to find their ads
  static var adSkippingTranscribeEpisodes: String { return L10n.adZappingTr("ad_skipping_transcribe_episodes", fallback: "Transcribe Episodes") }
  /// Switch in a podcast's settings that turns on or off finding the ads in its transcribed episodes and skipping them. Greyed out while Transcribe Episodes is off
  static var adSkippingFindAds: String { return L10n.adZappingTr("ad_skipping_find_ads", fallback: "Find Ads") }
  /// Status of a downloaded episode while Ad Zapping is switched off in its settings
  static var adSkippingStatusOff: String { return L10n.adZappingTr("ad_skipping_status_off", fallback: "Ad Zapping is off") }
  /// Status of a downloaded episode whose podcast has Transcribe Episodes turned off
  static var adSkippingStatusOffForPodcast: String { return L10n.adZappingTr("ad_skipping_status_off_for_podcast", fallback: "Ad Zapping is off for this podcast") }
  /// Status of a downloaded episode that has been transcribed, whose podcast has Find Ads turned off, so its ads aren't found
  static var adSkippingStatusTranscribed: String { return L10n.adZappingTr("ad_skipping_status_transcribed", fallback: "Transcribed, not finding ads") }
  /// Status of a downloaded episode that hasn't been transcribed yet, whose podcast has Find Ads turned off, so its ads won't be found
  static var adSkippingStatusNotTranscribed: String { return L10n.adZappingTr("ad_skipping_status_not_transcribed", fallback: "Not transcribed, not finding ads") }
  /// Button that transcribes a downloaded episode now, for a podcast that has Find Ads turned off
  static var adSkippingTranscribe: String { return L10n.adZappingTr("ad_skipping_transcribe", fallback: "Transcribe") }
  /// Button that opens an episode's whole transcript, and the title of the screen showing it
  static var adZappingTranscript: String { return L10n.adZappingTr("ad_zapping_transcript", fallback: "Transcript") }
  /// Shown on the transcript screen when no words were transcribed in the episode
  static var adZappingTranscriptEmpty: String { return L10n.adZappingTr("ad_zapping_transcript_empty", fallback: "No words were transcribed in this episode") }
  /// Shown on the transcript screen when the episode's transcript is no longer saved
  static var adZappingTranscriptMissing: String { return L10n.adZappingTr("ad_zapping_transcript_missing", fallback: "This episode's transcript isn't saved any more") }
  /// Title of the screen, and the Profile row that opens it, listing downloaded episodes and what Ad Zapping found in them
  static var adScanningTitle: String { return L10n.adZappingTr("ad_scanning_title", fallback: "Ad Zapping") }
  /// Status of an episode where so many ads were found that the result can't be right, so none are skipped. %1$@ is the number of ads and %2$@ is their total length, like 12:30
  static func adSkippingStatusSuspect(_ p1: Any, _ p2: Any) -> String {
    return L10n.adZappingTr("ad_skipping_status_suspect", String(describing: p1), String(describing: p2), fallback: "Looks wrong, not zapping: %1$@ ads · %2$@")
  }
  /// How long an episode took to transcribe. %1$@ is the length of the audio, like 26:00, %2$@ is how long it took, like 1:12, and %3$@ is how many times faster than real time that was, like 21.7
  static func adScanningTimingsTranscribed(_ p1: Any, _ p2: Any, _ p3: Any) -> String {
    return L10n.adZappingTr("ad_scanning_timings_transcribed", String(describing: p1), String(describing: p2), String(describing: p3), fallback: "Transcribed %1$@ of audio in %2$@ (%3$@× real time)")
  }
  /// Shown instead of the transcription time when an episode's saved transcript was used again
  static var adScanningTimingsReused: String { return L10n.adZappingTr("ad_scanning_timings_reused", fallback: "Reused the saved transcript") }
  /// How long the rest of a scan took. %1$@ is finding the ads, %2$@ is placing their edges on exact words, and %3$@ is moving the edges onto nearby silences in the audio, each like 8.2s or 1:05
  static func adScanningTimingsSteps(_ p1: Any, _ p2: Any, _ p3: Any) -> String {
    return L10n.adZappingTr("ad_scanning_timings_steps", String(describing: p1), String(describing: p2), String(describing: p3), fallback: "Find ads %1$@ · Refine edges %2$@ · Snap to audio %3$@")
  }
  /// How many of the ads' edges were moved onto a silence or a change in loudness in the audio. %1$@ is how many moved and %2$@ is how many edges there are, like 5 of 8
  static func adScanningTimingsSnappedEdges(_ p1: Any, _ p2: Any) -> String {
    return L10n.adZappingTr("ad_scanning_timings_snapped_edges", String(describing: p1), String(describing: p2), fallback: "%1$@ of %2$@ edges snapped to the audio")
  }
  /// Shown when the episode's audio couldn't be read, so the ads' edges couldn't be lined up with it
  static var adScanningTimingsAudioUnreadable: String { return L10n.adZappingTr("ad_scanning_timings_audio_unreadable", fallback: "Couldn't read the audio to snap edges") }
  /// Header of the ad skipping settings section that limits which downloads are scanned, to keep down the cost and battery use
  static var adSkippingLimitsHeader: String { return L10n.adZappingTr("ad_skipping_limits_header", fallback: "Limits") }
  /// Footer of the ad skipping limits section, explaining what the Up Next setting above it does
  static var adSkippingLimitsFooter: String { return L10n.adZappingTr("ad_skipping_limits_footer", fallback: "Ads are found in the episode that's playing and the ones at the top of Up Next, since finding them costs money. Other downloads are transcribed on your phone while it's charging, ready for when they move up. On battery, only episodes about to be scanned are transcribed, and none in Low Power Mode.") }
  /// Label of the setting choosing how many episodes at the top of Up Next have their ads found
  static var adSkippingUpNextLimit: String { return L10n.adZappingTr("ad_skipping_up_next_limit", fallback: "Find Ads In") }
  /// Option for the ad scanning Up Next setting: only the next episode in Up Next, as well as the one playing
  static var adSkippingUpNextLimitSingular: String { return L10n.adZappingTr("ad_skipping_up_next_limit_singular", fallback: "Next Episode") }
  /// Option for the ad scanning Up Next setting: this many episodes at the top of Up Next, as well as the one playing. %1$@ is the number, like 3
  static func adSkippingUpNextLimitPlural(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_skipping_up_next_limit_plural", String(describing: p1), fallback: "Next %1$@ Episodes")
  }
  /// Option for the ad scanning Up Next setting: find the ads in every downloaded episode
  static var adSkippingUpNextLimitAll: String { return L10n.adZappingTr("ad_skipping_up_next_limit_all", fallback: "All Downloads") }
  /// Status of a downloaded episode that's been transcribed, but whose ads won't be found until it's near the top of Up Next
  static var adSkippingStatusWaitingForUpNext: String { return L10n.adZappingTr("ad_skipping_status_waiting_for_up_next", fallback: "Transcribed, waiting for Up Next") }
  /// Status of a downloaded episode that won't be transcribed until the phone is charging
  static var adSkippingStatusWaitingForPower: String { return L10n.adZappingTr("ad_skipping_status_waiting_for_power", fallback: "Waiting for charging to transcribe") }
  /// Which model found an episode's ads, shown when its row is expanded. %1$@ is the model, like anthropic/claude-sonnet-5.5 or "On device"
  static func adScanningFoundBy(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_scanning_found_by", String(describing: p1), fallback: "Found by %1$@")
  }
  /// Accessibility label for the button that plays an episode from just before an ad that was found, without skipping it
  static var adScanningPlayAd: String { return L10n.adZappingTr("ad_scanning_play_ad", fallback: "Play this ad") }
  /// Shown under an ad that was found when the transcript it was found in is no longer saved, so its words can't be shown
  static var adScanningTranscriptMissing: String { return L10n.adZappingTr("ad_scanning_transcript_missing", fallback: "The transcript for this ad wasn't saved") }
  /// Shown under an ad that was found when no words were transcribed within it
  static var adScanningTranscriptEmpty: String { return L10n.adZappingTr("ad_scanning_transcript_empty", fallback: "No words were transcribed in this ad") }
  /// Button that shows the whole transcript of an ad that was found
  static var adScanningShowMore: String { return L10n.adZappingTr("ad_scanning_show_more", fallback: "Show more") }
  /// Button that shortens the transcript of an ad that was found back to a few lines
  static var adScanningShowLess: String { return L10n.adZappingTr("ad_scanning_show_less", fallback: "Show less") }

  /// Status of an episode that isn't downloaded, since Ad Zapping only finds ads in downloads
  static var adSkippingStatusNotDownloaded: String { return L10n.adZappingTr("ad_skipping_status_not_downloaded", fallback: "Not downloaded. Ads are found once it's downloaded.") }
  /// Header above the errors an episode's scans have hit, in its Ad Zapping section
  static var adZappingErrorsHeader: String { return L10n.adZappingTr("ad_zapping_errors_header", fallback: "Errors") }
  /// Which step of a scan an error happened in: transcribing the episode on device
  static var adZappingErrorStepTranscribing: String { return L10n.adZappingTr("ad_zapping_error_step_transcribing", fallback: "Transcribing") }
  /// Which step of a scan an error happened in: a model finding the ads in the transcript
  static var adZappingErrorStepFindingAds: String { return L10n.adZappingTr("ad_zapping_error_step_finding_ads", fallback: "Finding ads") }
  /// Which step of a scan an error happened in: finding the ads in the first few minutes while the rest is transcribed
  static var adZappingErrorStepEarlyScan: String { return L10n.adZappingTr("ad_zapping_error_step_early_scan", fallback: "Finding ads in the first few minutes") }
  /// How many times in a row an error happened, shown only when it's more than once. %1$@ is the number of times
  static func adZappingErrorRepeated(_ p1: Any) -> String {
    return L10n.adZappingTr("ad_zapping_error_repeated", String(describing: p1), fallback: "%1$@ times")
  }
  /// Row on the Stats screen, below Auto Skipping, for how much of the Auto Skipping time was ads skipped by Ad Zapping. Ad Zapping is the feature's name
  static var adSkippingStats: String { return L10n.adZappingTr("ad_skipping_stats", fallback: "Including Ad Zapping") }

  private static func adZappingTr(_ key: String, _ args: CVarArg..., fallback value: String) -> String {
    let format = localizedFormat(key, "AdZapping", value)
    return String(format: format, locale: Locale.current, arguments: args)
  }
}
// swiftlint:enable line_length
