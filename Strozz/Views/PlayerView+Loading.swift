import AVKit
import SwiftUI
import UIKit

// Stream loading, quality application, playback start/latency monitoring, watchdog, stall recovery, offline handling, and channel metadata.
extension PlayerView {
  // MARK: - Loading

  func loadInitialSource(reason: String = "initial") async {
    model.audioTakeoverTask?.cancel()
    model.audioTakeoverTask = nil
    model.startupAudioClaimUntil = nil
    model.startupAudioClaimUsed = false
    model.audioInterrupted = false
    if model.livePlatform == .kick {
      recordPlaybackEvent("initial_source_selected", attributes: ["source": "kick"])
      await load(reason: reason)
      return
    }
    let login = currentLiveTarget.channel
    let sessionID = model.playbackTelemetry.sessionID
    let generation = model.altRecovery.generation
    let creatorGeneration = model.creatorSession.generation
    if model.multiviewContext == nil, preferYouTubeSource,
      livePlaybackProfile != .nativeLowLatency, !didManuallySelectSource,
      let target = model.creatorSession.sources?.youtube {
      do {
        let source = try await LivePlaybackStartup.resolveYouTube {
          try Task.checkCancellation()
          return LivePlaybackStartup.YouTubeSource(
            target: target, live: try await model.resolveYouTubeLive(target))
        }
        guard !Task.isCancelled, login == currentLiveTarget.channel,
          creatorGeneration == model.creatorSession.generation,
          target == model.creatorSession.sources?.youtube,
          sessionID == model.playbackTelemetry.sessionID,
          generation == model.altRecovery.generation, !didManuallySelectSource else { return }
        youtubeAutoResolvedTarget = source.target
        applyExperimentalYouTubeSettings()
        youtubeSourceAvailable = true
        recordPlaybackEvent("initial_source_selected", attributes: ["source": "youtube"])
        await switchToAltYouTubeSource(resolved: source.live, resolvedTarget: source.target)
        return
      } catch {
        guard !Task.isCancelled, login == currentLiveTarget.channel,
          creatorGeneration == model.creatorSession.generation,
          target == model.creatorSession.sources?.youtube,
          sessionID == model.playbackTelemetry.sessionID,
          generation == model.altRecovery.generation, !didManuallySelectSource else { return }
        recordPlaybackEvent(
          "initial_source_fallback", level: .warning,
          attributes: AltSourceService.errorAttributes(error).merging(["to_source": "twitch"]) { _, new in new }
        )
      }
    }
    guard !Task.isCancelled, backgroundedAt == nil, !isMultiviewBrowsing else { return }
    guard StreamPlatformPreferences.shared.selection.includes(currentLiveTarget.platform) else {
      errorMessage = PlatformLiveTarget.Failure.disabledPlatform(currentLiveTarget.platform).localizedDescription
      recordPlaybackEvent("load_blocked", level: .warning, attributes: ["cause": "platform_disabled"])
      return
    }
    recordPlaybackEvent("initial_source_selected", attributes: ["source": "twitch"])
    await load(reason: reason)
  }

  enum LoadTimeoutError: LocalizedError {
    case timedOut
    case noPlaybackProgress

    var errorDescription: String? {
      switch self {
      case .timedOut:
        return "Timed out while loading this stream."
      case .noPlaybackProgress:
        return "Stream did not start playback in time."
      }
    }
  }

  func load(maxAttempts: Int = 3, reason: String = "initial")
    async
  {
    guard !Task.isCancelled, backgroundedAt == nil, !isMultiviewBrowsing else { return }
    // While the experimental alternate source (YouTube simulcast) is active the
    // player holds a plain non-Twitch item. Every `load()` rebuilds the proxied
    // Twitch pipeline via `makeItem` and re-arms the Twitch control loops, which
    // would clobber the alt item (and the loops then seek it backward). Ignore
    // reloads — from proxy/rewind toggles, stability mode, or stall recovery —
    // until the user switches back to Twitch (`switchToTwitchSource`).
    guard !isUsingAltSource else {
      recordPlaybackEvent(
        "load_suppressed",
        attributes: ["reason": reason, "cause": "alternate_source_active"]
      )
      return
    }
    if model.nativeFallbackReason != nil {
      model.nativeFallbackReason = nil
      model.nativeRecovery = NativePlaybackRecovery()
    }
    stopPlaybackWatchdog()
    let telemetrySessionID = model.playbackTelemetry.sessionID
    let sourceGeneration = model.altRecovery.generation
    let loadingChannel = activeChannel
    recordPlaybackEvent(
      "load_started",
      attributes: ["reason": reason],
      counters: ["max_attempts": maxAttempts]
    )
    model.beginPlaybackLoad()
    player.appliesMediaSelectionCriteriaAutomatically = true

    var lastError: Error?
    for attempt in 1...maxAttempts {
      guard telemetrySessionID == model.playbackTelemetry.sessionID,
        loadingChannel == activeChannel, sourceGeneration == model.altRecovery.generation,
        backgroundedAt == nil else { return }
      let attemptStartedAt = ProcessInfo.processInfo.systemUptime
      recordPlaybackEvent(
        "load_attempt_started",
        attributes: ["reason": reason],
        counters: ["attempt": attempt]
      )
      do {
        let resolved = try await resolvePlaybackWithTimeout()
        guard telemetrySessionID == model.playbackTelemetry.sessionID,
          loadingChannel == activeChannel, sourceGeneration == model.altRecovery.generation else { return }
        recordPlaybackEvent(
          "playback_resolved",
          metrics: ["resolve_duration_seconds": ProcessInfo.processInfo.systemUptime - attemptStartedAt],
          counters: [
            "attempt": attempt,
            "quality_count": resolved.qualities.count,
          ]
        )
        // The view was dismissed (its `.task` cancelled) while we were resolving.
        // Bail out instead of resurrecting playback on an orphaned AVPlayer, which
        // would keep audio running off-screen — and double up if the user reopens
        // the stream.
        guard backgroundedAt == nil else { return }
        if Task.isCancelled {
          recordPlaybackEvent(
            "load_cancelled",
            level: .warning,
            attributes: ["reason": reason],
            counters: ["attempt": attempt]
          )
          player.pause()
          replacePlaybackItem(with: nil)
          return
        }
        // A manual pick may have promoted the alternate source while this
        // Twitch resolve was in flight. Bail
        // before swapping in the Twitch item / re-arming the Twitch-only control
        // loops, so we don't clobber the alt source or cause a visible flap.
        if isUsingAltSource {
          recordPlaybackEvent(
            "load_cancelled",
            attributes: ["reason": reason, "cause": "alternate_source_promoted"],
            counters: ["attempt": attempt]
          )
          isLoading = false
          return
        }
        playback = resolved
        replacePlaybackItem(with: makeItem(url: resolved.url(forQuality: preferredQuality)))
        if shouldPlayAltSource { startPlayback() }
        if model.audioSessionActivationFailed { return }

        let started = await waitForPlaybackStart()
        if model.nativeFallbackReason != nil { return }
        if model.audioSessionActivationFailed || model.audioInterrupted { return }
        guard telemetrySessionID == model.playbackTelemetry.sessionID,
          loadingChannel == activeChannel, sourceGeneration == model.altRecovery.generation else { return }
        if !started {
          if model.isUsingNativeHLS {
            recoverNativeHLS(.timeout)
            if await waitForPlaybackStart() {
              startLatencyMonitor()
              startPlaybackWatchdog()
              isLoading = false
              return
            }
            if model.nativeFallbackReason != nil { return }
          }
          throw LoadTimeoutError.noPlaybackProgress
        }

        recordPlaybackEvent(
          "playback_started",
          attributes: ["reason": reason],
          metrics: ["startup_duration_seconds": ProcessInfo.processInfo.systemUptime - attemptStartedAt],
          counters: ["attempt": attempt]
        )
        startLatencyMonitor()
        startPlaybackWatchdog()
        consecutiveLoadFailures = 0
        isLoading = false
        // Eagerly resolve the channel's in-progress broadcast VOD so the rewind
        // transport can present one continuous broadcast-length timeline (DVR
        // window + VOD) from the start. Non-blocking; falls back to the DVR-only
        // bar until/unless it resolves.
        if streamRewindEnabled && !isMultiviewCompact {
          Task { await resolveBroadcastVODIfNeeded() }
        }
        return
      } catch {
        guard !Task.isCancelled, telemetrySessionID == model.playbackTelemetry.sessionID,
          loadingChannel == activeChannel, sourceGeneration == model.altRecovery.generation else { return }
        lastError = error
        recordPlaybackEvent(
          "load_attempt_failed",
          level: .warning,
          attributes: PlaybackTelemetryRecorder.errorAttributes(error).merging(["reason": reason]) { _, new in new },
          metrics: ["attempt_duration_seconds": ProcessInfo.processInfo.systemUptime - attemptStartedAt],
          counters: ["attempt": attempt]
        )
        player.pause()
        replacePlaybackItem(with: nil)
        currentSourceURL = nil
        if attempt < maxAttempts {
          try? await Task.sleep(for: .seconds(Double(attempt)))
        }
      }
    }

    consecutiveLoadFailures += 1
    stopPlaybackWatchdog()
    stopLatencyMonitor()

    // An unavailable HLS playlist can mean expired media, not an ended stream.
    // Only a successful live-status lookup may label the channel offline.
    if !isVOD {
      let target = currentLiveTarget
      let status = await loadCurrentStreamStatus(activeChannel)
      guard !Task.isCancelled, telemetrySessionID == model.playbackTelemetry.sessionID,
        loadingChannel == activeChannel, sourceGeneration == model.altRecovery.generation,
        !isUsingAltSource, !isVOD, backgroundedAt == nil, target == currentLiveTarget else { return }
      recordPlaybackEvent(
        "stream_status_checked",
        attributes: ["status": status.rawValue, "reason": "load_failed"]
      )
      if status == .offline {
        presentOfflineState()
        return
      }
    }

    errorMessage = liveLoadErrorMessage(lastError, reason: reason)
    isLoading = false
    recordPlaybackEvent(
      "load_failed",
      level: .error,
      attributes: PlaybackTelemetryRecorder.errorAttributes(lastError).merging(["reason": reason]) { _, new in new },
      counters: ["attempts": maxAttempts]
    )
  }

  private func liveLoadErrorMessage(_ error: Error?, reason: String) -> String {
    if (error as? PlaybackError) == .offline || (error as? KickPlaybackService.Failure) == .offline {
      return String(localized: "Couldn't load the live video. Please try again.")
    }
    return error?.localizedDescription ?? "Failed to load stream (\(reason))."
  }

  func resolvePlaybackWithTimeout() async throws -> StreamPlayback {
    let target = currentLiveTarget
    let resolve = model.resolveLivePlayback
    return try await withThrowingTaskGroup(of: StreamPlayback.self) { group in
      group.addTask {
        try await resolve(target)
      }
      group.addTask {
        try await Task.sleep(for: .seconds(resolveTimeoutSeconds))
        throw LoadTimeoutError.timedOut
      }

      guard let first = try await group.next() else {
        throw LoadTimeoutError.timedOut
      }
      group.cancelAll()
      return first
    }
  }

  func waitForPlaybackStart() async -> Bool {
    var deadline = Date().addingTimeInterval(startupPlaybackTimeoutSeconds)
    var startingItem = player.currentItem
    var restartSerial = model.nativeRestartSerial

    while Date() < deadline {
      if model.nativeFallbackReason != nil { return false }
      if model.audioSessionActivationFailed { return false }
      if model.audioInterrupted || model.mediaServicesUnavailable {
        guard !Task.isCancelled else { return false }
        if model.audioInterrupted, model.audioTakeoverTask == nil { return false }
        deadline = Date().addingTimeInterval(startupPlaybackTimeoutSeconds)
        do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        continue
      }
      if model.nativeNeedsRefresh || restartSerial != model.nativeRestartSerial {
        guard let refresh = model.nativeRefreshTask else { return false }
        await refresh.value
        guard !Task.isCancelled, !model.nativeNeedsRefresh, backgroundedAt == nil else { return false }
        restartSerial = model.nativeRestartSerial
        startingItem = player.currentItem
        deadline = Date().addingTimeInterval(startupPlaybackTimeoutSeconds)
      }
      if Task.isCancelled || startingItem !== player.currentItem {
        return false
      }

      if let item = player.currentItem {
        if item.status == .failed {
          return false
        }
        if item.status == .readyToPlay, isUserPaused || isScrubbing {
          return true
        }
        if model.isUsingNativeHLS, !model.nativeStartupComplete {
          try? await Task.sleep(for: .milliseconds(50))
          continue
        }

        if model.startupProgress.observe(
          clock: CMTimeGetSeconds(item.currentTime()),
          isPlaying: player.timeControlStatus == .playing,
          now: ProcessInfo.processInfo.systemUptime
        ) {
          return true
        }
      }

      try? await Task.sleep(nanoseconds: startupPlaybackPollMilliseconds * 1_000_000)
    }

    return false
  }

  /// "Auto" plays the adaptive master playlist (ABR picks the rendition). Any
  /// explicit pick hard-pins that single rendition's media playlist instead, so
  /// ABR can't silently downshift to a blurrier variant. Note: on the master,
  /// `preferredPeakBitRate` is only a *ceiling* — ABR is still free to serve
  /// lower, which is exactly why selecting "1080p60" used to still look soft.
  /// In-band CEA-608 captions ride inside each rendition, so they survive the
  /// pin. The trade-off: a pinned rendition has no ABR fallback, so a stream
  /// whose bitrate exceeds the connection will rebuffer rather than drop down —
  /// "Auto" remains the safe choice for that case.
  func applyQualityPreference(_ option: String) {
    guard let playback else { return }
    switchToSourceIfNeeded(playback.url(forQuality: option))
    player.currentItem?.preferredPeakBitRate = 0
    applyMultiviewBudget()
  }

  /// Replaces the current item only when the underlying source actually changes,
  /// comparing against the real (pre-proxy) source URL.
  func switchToSourceIfNeeded(_ url: URL) {
    guard currentSourceURL != url || player.currentItem == nil else { return }
    let position = model.isUsingNativeHLS && (!pinnedToLive || isUserPaused)
      ? player.currentItem?.currentDate() : nil
    model.fallbackRestoreTask?.cancel()
    let item = makeItem(url: url)
    replacePlaybackItem(with: item)
    if let position {
      let generation = model.nativeGeneration
      let intent = model.nativePositionIntent
      model.fallbackRestoreTask = Task { @MainActor in
        await restoreNativePosition(position, item: item, generation: generation, intent: intent)
      }
    } else if shouldPlayAltSource {
      startPlayback()
    }
  }

  static func observesNativeDecodedFrames(environment: [String: String]) -> Bool {
    #if DEBUG
    return environment["STROZZ_NATIVE_FRAME_OBSERVER"] != "off"
    #else
    return true
    #endif
  }

  func makeItem(url: URL, diagnosticEnvironment: [String: String] = ProcessInfo.processInfo.environment) -> AVPlayerItem {
    cancelNativeCatchUp(reason: "source_change")
    model.nativeNeedsRefresh = false
    currentSourceURL = url
    let nativeVideo = playback?.qualities.first(where: { $0.url == url })?.isAudioOnly != true
    let nativeRoot = model.livePlatform == .kick && nativeVideo ? playback?.master ?? url : url
    let fixedID = model.livePlatform == .kick ? playback?.qualities.first(where: { $0.url == url })?.id : nil
    let reuseNative = model.nativeHLS?.sourceURL == nativeRoot
      && model.nativeHLS?.fixedRenditionID == fixedID && nativeVideo
      && !isVOD && !isUsingAltSource && !player.isExternalPlaybackActive
      ? model.nativeHLS : nil
    if reuseNative == nil { model.nativeHLS?.stop() }
    model.nativeHLS = nil
    model.isUsingNativeHLS = false
    model.nativeControlledAuto = false
    model.nativeParts = 0
    model.nativeLiveHoldBack = nil
    model.nativeSourceHasPrefetch = nil
    model.nativeSourceEdgeAge = nil
    if reuseNative == nil { model.nativeGeneration = UUID() }
    // Detach the outgoing item's resources before building its replacement so
    // nothing accumulates across quality/channel switches:
    //  - remove the previous decode-freeze frame tap (an AVPlayerItemVideoOutput
    //    left attached to a discarded item leaks; it only feeds the watchdog, so
    //    dropping it has no user-visible effect), and
    //  - clear the low-latency proxy's resource-loader delegate off the old
    //    (possibly proxied) AVURLAsset so stale loading requests for the
    //    discarded asset can't keep routing into the proxy.
    if let oldItem = player.currentItem {
      if let oldOutput = playerItemVideoOutput, oldItem.outputs.contains(oldOutput) {
        oldItem.remove(oldOutput)
      }
      (oldItem.asset as? AVURLAsset)?.resourceLoader.setDelegate(nil, queue: nil)
    }
    // The proxy is attached when EITHER low-latency promotion OR Stream Rewind
    // (DVR retention) is on. Each behavior is independent: promotion pulls the
    // live edge in, retention grows the seekable window for rewind.
    //
    // The stream-stability watchdog can veto promotion at runtime: on a
    // chronically-stalling stream the prefetch promotion is the destabilizer
    // (it shoves the playhead at a live edge the source can't sustain), so while
    // `isStreamUnstable` we drop promotion and — when Rewind isn't holding the
    // proxy on for DVR — detach the proxy entirely and play the plain Twitch
    // playlist, exactly as a manual "LL proxy off" would.
    let promotePrefetch = livePlaybackProfile.promotesPrefetch(
      legacyEnabled: lowLatencyProxyEnabled, unstable: isStreamUnstable)
    let useProxy = model.livePlatform == .twitch && (promotePrefetch || streamRewindEnabled)
    lowLatencyProxy.configure(
      promotePrefetch: promotePrefetch,
      retainHistory: streamRewindEnabled,
      windowSeconds: rewindWindowSeconds
    )
    let useNative = nativeVideo && !isVOD && !isUsingAltSource && !player.isExternalPlaybackActive
    let assetURL: URL
    if useNative {
      model.nativeFallbackReason = nil
      let generation = model.nativeGeneration
      let telemetry = model.playbackTelemetry
      let sessionID = telemetry.sessionID
      let trace: (@Sendable (NativeHLSPlaybackDiagnostic) -> Void)? = { [weak telemetry] detail in
        let dispatchedAt = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
          guard let telemetry, telemetry.sessionID == sessionID else { return }
          telemetry.recordEvent(detail.event.rawValue,
            attributes: detail.attributes.merging(["native_generation": generation.uuidString]) { _, new in new },
            metrics: PlaybackTelemetryRecorder.nativeDeliveryMetrics(detail.metrics, dispatchedAt: dispatchedAt),
            counters: detail.counters)
        }
      }
      let native = reuseNative ?? NativeLowLatencyHLS(sourceURL: nativeRoot, headers: livePlaybackHeaders,
        history: streamRewindEnabled ? rewindWindowSeconds : 12,
        masterPlaylist: nativeRoot == playback?.master ? playback?.masterPlaylist : nil,
        fixedRenditionID: fixedID,
        initialBudget: .init(
          maximumWidth: Int(model.multiviewContext?.qualityTier.maximumResolution.width ?? 0),
          maximumHeight: Int(model.multiviewContext?.qualityTier.maximumResolution.height ?? 0),
          maximumBitrate: model.multiviewContext?.qualityTier.targetBitrate ?? 0,
          videoIsHidden: model.multiviewContext?.videoIsVisible == false),
        diagnostic: { [weak telemetry] detail in
          let dispatchedAt = ProcessInfo.processInfo.systemUptime
          Task { @MainActor in
            guard let telemetry, telemetry.sessionID == sessionID else { return }
            // A recovery may replace the engine before this main-actor event runs.
            // Keep the originating generation rather than dropping that evidence.
            let retrying = detail.attributes["operation"] == "manifest_retry"
            let probing = detail.attributes["operation"] == "capacity_probe"
            telemetry.recordEvent(probing ? "native_hls_capacity_probe"
              : retrying ? "native_hls_manifest_retry" : "native_hls_failure",
              level: retrying || probing ? .warning : .error,
              attributes: detail.attributes.merging(["native_generation": generation.uuidString]) { _, new in new },
              metrics: PlaybackTelemetryRecorder.nativeDeliveryMetrics(detail.metrics, dispatchedAt: dispatchedAt),
              counters: detail.counters)
          }
        }, trace: trace) { reason in
          Task { @MainActor in
            guard generation == model.nativeGeneration, model.isUsingNativeHLS else { return }
            recoverNativeHLS(reason)
          }
        }
      playback?.masterPlaylist = nil
      model.nativeHLS = native
      model.isUsingNativeHLS = true
      assetURL = native.assetURL
    } else {
      assetURL = useProxy ? lowLatencyProxy.proxyURL(for: url) : url
    }
    let asset = AVURLAsset(
      url: assetURL,
      options: ["AVURLAssetHTTPHeaderFieldsKey": livePlaybackHeaders]
    )
    if let native = model.nativeHLS {
      asset.resourceLoader.setDelegate(native, queue: native.queue)
    } else if useProxy {
      // Promotes Twitch's #EXT-X-TWITCH-PREFETCH segments (which AVPlayer would
      // otherwise ignore) and/or retains seen segments to grow the rewind window.
      asset.resourceLoader.setDelegate(lowLatencyProxy, queue: lowLatencyProxy.callbackQueue)
    }
    let item = AVPlayerItem(asset: asset)
    // Buffer depth comes from the active profile: shallower for lower latency,
    // deeper to let ABR hold higher quality. (See LivePlaybackPolicy.)
    item.preferredForwardBufferDuration = activeLivePlaybackPolicy.preferredForwardBufferDuration
    if let context = model.multiviewContext {
      item.preferredMaximumResolution = context.qualityTier.maximumResolution
      item.preferredPeakBitRate = Double(context.qualityTier.targetBitrate)
    }
    // Let AVPlayer establish the initial LL-HLS start, then disable its
    // seek-on-rebuffer behavior as soon as startup progress is established.
    item.automaticallyPreservesTimeOffsetFromLive = model.isUsingNativeHLS && pinnedToLive && !isUserPaused
    // The adaptive-rate controller nudges the live rate a few percent either side
    // of 1.0 (anti-stall slow-down / gentle catch-up); time-domain pitch correction
    // keeps the audio natural through those small changes.
    item.audioTimePitchAlgorithm = .timeDomain
    // Keep refreshing the live playlist while paused so the seekable (rewind)
    // window keeps growing and pause-then-resume stays inside the DVR window.
    item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
    // The DEBUG-only control isolates the auxiliary frame tap, not the renderer.
    // An empty pixel format avoids requesting colour conversion for the watchdog.
    playerItemVideoOutput = nil
    if !useNative || Self.observesNativeDecodedFrames(environment: diagnosticEnvironment) {
      let videoOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: [:])
      item.add(videoOutput)
      playerItemVideoOutput = videoOutput
    }
    videoDecodeFrozenSince = nil
    return item
  }

  func failNativeHLS(_ reason: NativeHLSError) {
    guard model.isUsingNativeHLS, !model.nativeNeedsRefresh, backgroundedAt == nil else { return }
    if presentConfirmedBroadcastEndIfNeeded(terminalFailure: true) { return }
    recordPlaybackEvent("native_hls_failed", level: .error, attributes: ["reason": reason.rawValue])
    replacePlaybackItem(with: nil)
    playerItemVideoOutput = nil
    model.nativeRefreshTask = nil
    model.nativeFallbackReason = reason.rawValue
    errorMessage = String(localized: "Native playback failed. \(reason.rawValue) Try Again to reconnect.")
    showChatSettings = false
    showRewards = false
    showControls = false
    isLoading = false
    player.pause()
    stopLatencyMonitor()
    stopPlaybackWatchdog()
    probeOfflineIfStreamEnded(allowMissingItem: true)
  }

  func recoverNativeHLS(
    _ reason: NativeHLSError,
    resolve: (@MainActor () async throws -> StreamPlayback)? = nil
  ) {
    guard model.isUsingNativeHLS, !model.nativeNeedsRefresh,
      backgroundedAt == nil, !isUsingAltSource, !isVOD, !isOffline else { return }
    if PlaybackAudioSession.isMediaServicesReset(player.error)
      || PlaybackAudioSession.isMediaServicesReset(player.currentItem?.error) {
      handleMediaServicesReset(resolve: resolve)
      return
    }
    if presentConfirmedBroadcastEndIfNeeded(terminalFailure: true) { return }
    guard model.nativeRecovery.takeRetry(for: reason) else {
      failNativeHLS(reason)
      return
    }
    model.nativeRestartSerial += 1
    recordAudioPlaybackState(reason: "before_native_retry")
    recordPlaybackEvent("native_hls_retry", level: .warning,
      attributes: ["reason": reason.rawValue],
      counters: ["attempts_in_window": model.nativeRecovery.attempts.count])
    suspendNativePlayback(reason: "native_retry")
    refreshNativeAfterSuspension(reason: "native_retry", resolve: resolve)
  }

  func canResumeFallback(item: AVPlayerItem, generation: UUID) -> Bool {
    !Task.isCancelled && item === player.currentItem && generation == model.nativeGeneration
      && shouldPlayAltSource && !isOffline && !vodHandoffTransitionInFlight
  }

  func prepareNativeLiveResume() {
    model.nativePositionIntent = UUID()
    model.nativeResumePosition = nil
    isUserPaused = false
    pinnedToLive = true
  }

  func restoreNativePosition(_ position: Date, item: AVPlayerItem, generation: UUID, intent: UUID,
                             resumeLiveIfUnavailable: Bool = false) async {
    let restored = await PlaybackPositionRestoration.restore(position, on: item) {
      item === player.currentItem && generation == model.nativeGeneration
        && intent == model.nativePositionIntent
    }
    guard !Task.isCancelled, item === player.currentItem, generation == model.nativeGeneration,
      intent == model.nativePositionIntent else { return }
    let positionError = item.currentDate().map { $0.timeIntervalSince(position) }
    recordPlaybackEvent("native_hls_position_restore",
      metrics: positionError.map { ["position_error_seconds": $0] } ?? [:],
      flags: ["restored": restored])
    guard restored else {
      if resumeLiveIfUnavailable, model.isUsingNativeHLS, !model.nativeNeedsRefresh,
        !isOffline, !isVOD, !isUsingAltSource, canStartPlayback, scrubTargetSeconds == nil,
        !vodHandoffTransitionInFlight {
        recordPlaybackEvent("native_hls_position_restore_to_live", level: .warning)
        prepareNativeLiveResume()
        startPlayback()
        return
      }
      player.pause()
      errorMessage = String(localized: "Couldn't restore the previous playback position. Return to live to continue.")
      recordPlaybackEvent("native_hls_position_restore_failed", level: .error)
      return
    }
    model.nativeStartupComplete = true
    if canResumeFallback(item: item, generation: generation) { startPlayback() }
  }

  func suspendNativePlayback(reason: String = "background") {
    model.routeResumeTask?.cancel()
    model.qualitySwitchTask?.cancel()
    cancelNativeStartup()
    cancelNativeCatchUp(reason: reason)
    guard model.isUsingNativeHLS else { return }
    model.nativeNeedsRefresh = true
    model.nativeResumePosition = (!pinnedToLive || isUserPaused) ? player.currentItem?.currentDate() : nil
    model.nativeRefreshTask?.cancel()
    model.nativeRefreshTask = nil
    model.fallbackRestoreTask?.cancel()
    model.nativeGeneration = UUID()
    model.nativeHLS?.stop()
    model.nativeHLS = nil
    player.pause()
    recordPlaybackEvent("native_hls_suspended", attributes: ["reason": reason])
  }

  func refreshNativeAfterSuspension(
    reason: String = "suspension",
    resolve: (@MainActor () async throws -> StreamPlayback)? = nil
  ) {
    guard model.nativeNeedsRefresh, !isMultiviewBrowsing else { return }
    model.beginPlaybackLoad()
    model.nativeRefreshTask?.cancel()
    let generation = model.nativeGeneration
    let sessionID = model.playbackTelemetry.sessionID
    let channel = activeChannel
    let target = currentLiveTarget
    let initialPosition = model.nativeResumePosition
    let initialIntent = model.nativePositionIntent
    let initiallyPaused = isUserPaused
    model.nativeRefreshTask = Task { @MainActor in
      defer {
        if generation == model.nativeGeneration { model.nativeRefreshTask = nil }
      }
      @MainActor func isCurrentRefresh() -> Bool {
        !Task.isCancelled && model.nativeNeedsRefresh && generation == model.nativeGeneration
          && sessionID == model.playbackTelemetry.sessionID && channel == activeChannel
          && backgroundedAt == nil && !isUsingAltSource && !isVOD && !model.mediaServicesUnavailable
          && target == currentLiveTarget
      }
      var resolutionAttempt = 0
      let resolutionStarted = ProcessInfo.processInfo.systemUptime
      @MainActor func resolveFreshSource() async throws -> StreamPlayback {
        while true {
          guard isCurrentRefresh() else { throw CancellationError() }
          resolutionAttempt += 1
          do {
            if let resolve { return try await resolve() }
            return try await resolvePlaybackWithTimeout()
          } catch {
            guard isCurrentRefresh() else { throw CancellationError() }
            guard resolutionAttempt < 3, model.nativeRecovery.takeResolutionRetry(for: error) else {
              throw error
            }
            recordPlaybackEvent("native_hls_resume_retry", level: .warning,
              attributes: PlaybackTelemetryRecorder.errorAttributes(error)
                .merging(["reason": reason]) { _, new in new },
              counters: ["resolution_attempt": resolutionAttempt,
                         "attempts_in_window": model.nativeRecovery.attempts.count])
            try await Task.sleep(for: .milliseconds(500))
          }
        }
      }
      do {
        let resolved = try await resolveFreshSource()
        guard isCurrentRefresh() else { return }
        recordPlaybackEvent("native_hls_resume_resolved", attributes: ["reason": reason],
          metrics: ["resolve_duration_seconds": ProcessInfo.processInfo.systemUptime - resolutionStarted],
          counters: ["resolution_attempt": resolutionAttempt])
        let intent = model.nativePositionIntent
        let position = intent == initialIntent ? initialPosition
          : ((!pinnedToLive || isUserPaused) ? player.currentItem?.currentDate() : nil)
        playback = resolved
        model.nativeFallbackReason = nil
        let item = makeItem(url: resolved.url(forQuality: preferredQuality))
        if reason == "suspension" || model.mediaServicesResetPending {
          // Video progress does not prove the old audio renderer survived suspension.
          rebuildPlaybackPlayer(reason: model.mediaServicesResetPending
            ? "media_services_reset" : "native_foreground_refresh", isFailure: false)
          model.mediaServicesResetPending = false
        }
        replacePlaybackItem(with: item)
        recordPlaybackEvent(reason == "suspension"
          ? "native_hls_fresh_source_after_suspension" : "native_hls_fresh_source_after_failure")
        if let position {
          await restoreNativePosition(position, item: item, generation: model.nativeGeneration, intent: intent,
            resumeLiveIfUnavailable: reason == "suspension" && intent == initialIntent && initiallyPaused == isUserPaused)
          if item === player.currentItem, model.nativeStartupTask == nil { isLoading = false }
        } else if shouldPlayAltSource {
          startPlayback()
        } else {
          isLoading = false
        }
        guard !Task.isCancelled, item === player.currentItem, backgroundedAt == nil else { return }
        if !isVOD {
          startLatencyMonitor()
          startPlaybackWatchdog()
        }
      } catch {
        guard isCurrentRefresh() else { return }
        let status = await loadCurrentStreamStatus(channel)
        guard isCurrentRefresh() else { return }
        recordPlaybackEvent("stream_status_checked",
          attributes: ["status": status.rawValue, "reason": "native_refresh_failed"])
        if status == .offline {
          presentOfflineState()
          return
        }
        errorMessage = liveLoadErrorMessage(error, reason: reason)
        isLoading = false
        recordPlaybackEvent("native_hls_resume_failed", level: .error,
          attributes: PlaybackTelemetryRecorder.errorAttributes(error).merging(["reason": reason]) { _, new in new },
          metrics: ["resolve_duration_seconds": ProcessInfo.processInfo.systemUptime - resolutionStarted],
          counters: ["resolution_attempt": resolutionAttempt])
      }
    }
  }

  /// "Behind live" as the viewer actually experiences it: how far behind the real
  /// broadcast the on-screen picture is. That is the wall-clock delay
  /// (`now − EXT-X-PROGRAM-DATE-TIME` at the playhead) — the same value used to
  /// sync chat. It is the honest "glass-to-glass-ish" number; for a Twitch
  /// low-latency stream it lands around ~5-15s.
  ///
  /// We deliberately do NOT lead with the seekable-edge gap. That only measures
  /// the small in-buffer distance to the tail of the playlist we currently hold
  /// (~2-6s), so it collapses toward ~0 whenever the playhead is near the edge —
  /// reading "2s behind" while the picture is really 10-15s behind the broadcast.
  /// The edge gap is kept only as a fallback when no PROGRAM-DATE-TIME is present,
  /// and is still surfaced separately in the Diagnostics overlay.
  var rawLatencySeconds: Double? {
    if model.isUsingNativeHLS, wallClockLowConfidenceStreak >= wallClockUnavailableSamples { return nil }
    return wallClockLatencySeconds ?? liveEdgeLatencySeconds
  }

  /// Smoothed value actually shown in the UI, to stop the number jumping around.
  var measuredLatencySeconds: Double? {
    smoothedLatencySeconds ?? rawLatencySeconds
  }

  /// True while playback is active but the latency reading hasn't settled yet.
  /// The estimate can read low or jump around for the first samples after a
  /// (re)start, so we wait for it to stabilise (and clear a plausible floor)
  /// before trusting it, with a hard sample cap as a backstop.
  var isLatencyWarmingUp: Bool {
    guard isPlaybackActive else { return false }
    guard let seconds = measuredLatencySeconds else { return true }
    if latencySampleCount >= latencyWarmUpMaxSamples { return false }
    if latencySampleCount < latencyWarmUpMinSamples { return true }
    if seconds < latencyPlausibleFloorSeconds { return true }
    return latencyStableCount < latencyStableSamplesRequired
  }

  var latencyColor: Color {
    if model.isUsingNativeHLS {
      switch model.nativeLivePosition.state {
      case .checking, .paused: return .gray
      case .live: return .green
      case .behind(let seconds): return seconds <= 8 ? .yellow : .orange
      }
    }
    guard let seconds = measuredLatencySeconds, !isLatencyWarmingUp else { return .gray }
    if seconds <= 8 { return .green }
    if seconds <= 15 { return .yellow }
    return .orange
  }

  var latencyLabel: String {
    guard isPlaybackActive else {
      return "Waiting for playback"
    }
    if model.isUsingNativeHLS {
      guard let seconds = model.chatSyncBaseline.liveEdgeDelay else { return String(localized: "Checking live") }
      return formatLatencySeconds(seconds)
    }
    guard let seconds = measuredLatencySeconds else {
      return "Latency unavailable"
    }
    if isLatencyWarmingUp {
      return "Estimating latency…"
    }
    return formatLatencySeconds(seconds)
  }

  func formatLatencySeconds(_ seconds: Double) -> String {
    let clamped = max(0, seconds)
    let number = clamped.formatted(.number.precision(.fractionLength(clamped < 10 ? 2 : 0)))
    return String(localized: "\(number)s")
  }

  func configurePlayerForLive() {
    // Always minimize stalling. Disabling this starves the buffer and caused
    // hard freezes on-device; the latency win comes from the proxy instead.
    player.automaticallyWaitsToMinimizeStalling = true
    recordPlaybackEvent(
      "player_configured",
      flags: ["automatically_waits_to_minimize_stalling": true]
    )
  }

  func startPlayback() {
    guard !isUserPaused, !isScrubbing, !isSleeping, backgroundedAt == nil,
      channelPageTarget == nil, preparePlaybackAudio(reason: "play") else { return }
    didRequestPlayback = true
    if isLoading, model.startupAudioClaimUntil == nil, !model.startupAudioClaimUsed {
      model.startupAudioClaimUntil = Date().addingTimeInterval(8)
    }
    recordPlaybackEvent(
      "play_requested",
      attributes: ["start_policy": "native_buffering"],
      metrics: ["rate": 1.0]
    )
    if model.isUsingNativeHLS, !model.nativeStartupComplete, pinnedToLive {
      startNativePlaybackAtLiveEdge()
      return
    }
    if model.isUsingNativeHLS { model.nativeStartupComplete = true }
    player.play()
  }

  func startLatencyMonitor() {
    stopLatencyMonitor(clearPlaybackIntent: false)
    latencyTask = Task {
      while !Task.isCancelled {
        await MainActor.run {
          updateLatencyMetrics()
          updateResolvedQuality()
          updateSmoothedLatency()
          sampleDiagnostics()
          updateAltSourceDiagnostics()
          // Push the rendered badge values into the observed readout (deduped),
          // so only the badge leaf updates — not the whole player every tick.
          latencyReadout.update(color: latencyColor, label: latencyLabel)
          updateRewindReadout()
        }
        await updateNativeCatchUp()
        await updateChatSyncBaseline()
        try? await Task.sleep(for: .seconds(1))
      }
    }
    if !isUsingAltSource { startRateController() }
  }

  /// Runs the adaptive playback-rate controller on its own fast cadence so the
  /// anti-stall slow-down reacts to a draining buffer well before it empties.
  func startRateController() {
    stopRateController()
    guard !model.isUsingNativeHLS else { return }
    rateControlTask = Task {
      while !Task.isCancelled {
        await MainActor.run {
          applyLiveLatencyCorrection()
        }
        try? await Task.sleep(for: .seconds(rateControlIntervalSeconds))
      }
    }
  }

  func stopRateController() {
    rateControlTask?.cancel()
    rateControlTask = nil
  }

  func stopLatencyMonitor(clearPlaybackIntent: Bool = true) {
    cancelNativeCatchUp(reason: "monitor_stopped")
    latencyTask?.cancel()
    latencyTask = nil
    stopRateController()
    latencyReadout.update(color: .gray, label: "Waiting for playback")
    wallClockLatencySeconds = nil
    liveEdgeLatencySeconds = nil
    smoothedLatencySeconds = nil
    latencySampleCount = 0
    latencyStableCount = 0
    isPlaybackActive = false
    if clearPlaybackIntent {
      didRequestPlayback = false
    }
    edgeLatencyLowConfidenceStreak = 0
    wallClockLowConfidenceStreak = 0
    lastPlaybackDateSample = nil
    lastPlaybackTimeSampleSeconds = nil
    diagIsFrozen = false
    mon.playbackDateContinuity = PlaybackDateContinuity()
    diagFrozenSince = nil
  }

  func startPlaybackWatchdog() {
    stopPlaybackWatchdog()
    playbackWatchdogTask = Task {
      while !Task.isCancelled {
        await MainActor.run {
          guard !Task.isCancelled else { return }
          samplePlaybackHealth()
        }
        try? await Task.sleep(for: .seconds(playbackWatchdogIntervalSeconds))
      }
    }
  }

  func stopPlaybackWatchdog() {
    playbackWatchdogTask?.cancel()
    playbackWatchdogTask = nil
    resetPlaybackHealth()
  }

  func resetPlaybackHealth() {
    model.nativeBufferedStallRecovery = NativeBufferedStallRecovery()
    model.offlineProbeTask?.cancel()
    model.offlineProbeTask = nil
    mon.resetPlaybackHealth()
    lastStallNotificationAt = Date.distantPast
    diagWasStalled = false
    diagIsFrozen = false
    diagFrozenSince = nil
    diagLastPlayheadSeconds = nil
    diagLastSampleAt = nil
    videoDecodeFrozenSince = nil
  }

  /// Restore live-following after suspension without overriding a deliberate
  /// pause/rewind. Rebuild the item: seeking the old tail can still land behind
  /// because that playlist stopped refreshing while the app was suspended.
  func handleReturnToForeground() {
    guard let leftAt = backgroundedAt else { return }
    backgroundedAt = nil
    // Interruption-ended notifications may be lost across suspension. A fresh
    // activation will either restore audio or surface an error; user pause stays intact.
    if model.audioInterrupted {
      model.audioInterrupted = false
      errorMessage = nil
      recordPlaybackEvent("audio_interruption_rechecked_on_foreground")
    }
    model.channelMetadataTask?.cancel()
    model.channelMetadataTask = Task { await refreshChannelMetadata() }
    resetPlaybackHealth()
    let backgroundDuration = Date().timeIntervalSince(leftAt)
    let restoreLive = model.endPlaybackAbsence(
      .background, isVOD: isVOD, isAtLiveEdge: isFollowingLiveEdge)
    recordPlaybackEvent(
      "playback_returned",
      attributes: ["from": "background"],
      metrics: ["background_duration_seconds": backgroundDuration],
      flags: ["restore_live": restoreLive, "still_away": model.livePlaybackReturn.isAway]
    )
    resumePlaybackAfterAbsence(restoreLive: restoreLive)
  }

  func resumePlaybackAfterAbsence(restoreLive: Bool) {
    guard !isOffline, !isSleeping, backgroundedAt == nil, channelPageTarget == nil,
      !model.multiviewSleepSuspended, !isMultiviewBrowsing,
      !model.livePlaybackReturn.isAway, !model.audioInterrupted,
      !model.mediaServicesUnavailable else { return }
    if model.mediaServicesResetPending {
      recoverMediaServicesIfNeeded()
      return
    }
    if model.nativeNeedsRefresh {
      refreshNativeAfterSuspension()
      return
    }
    if shouldPlayAltSource, !vodHandoffTransitionInFlight {
      if isVOD {
        resumePlayback()
      } else if restoreLive {
        reloadToLiveEdge()
      } else {
        startPlayback()
      }
    }
    if !isVOD {
      if latencyTask == nil { startLatencyMonitor() }
      if playbackWatchdogTask == nil { startPlaybackWatchdog() }
    }
    updateRewindReadout()
  }

  func triggerRecoveryIfAllowed(reason: String) {
    guard !isLoading, !isOffline, !isVOD, !isUsingAltSource, shouldPlayAltSource else { return }
    guard !isRecoveringPlayback else {
      recordPlaybackEvent(
        "recovery_suppressed",
        attributes: ["reason": reason, "cause": "already_recovering"]
      )
      return
    }
    let now = Date()
    guard now.timeIntervalSince(lastRecoveryAttemptAt) >= recoveryCooldownSeconds else {
      recordPlaybackEvent(
        "recovery_suppressed",
        attributes: ["reason": reason, "cause": "cooldown"],
        metrics: [
          "seconds_since_last_recovery": now.timeIntervalSince(lastRecoveryAttemptAt),
          "cooldown_seconds": recoveryCooldownSeconds,
        ]
      )
      return
    }
    lastRecoveryAttemptAt = now
    cancelNativeCatchUp(reason: "recovery_requested")
    recordPlaybackEvent(
      "recovery_requested",
      level: .warning,
      attributes: ["reason": reason]
    )
    let telemetrySessionID = model.playbackTelemetry.sessionID
    let generation = mon.healthGeneration
    Task {
      guard telemetrySessionID == model.playbackTelemetry.sessionID,
        generation == mon.healthGeneration, !Task.isCancelled else { return }
      await recoverFromPlaybackStall(reason: reason)
    }
  }

  /// Seconds value of the live seekable edge (end of the last seekable range),
  /// or `nil` when no live window exists yet.
  func liveSeekableEdgeSeconds(_ item: AVPlayerItem) -> Double? {
    guard let range = item.seekableTimeRanges.last?.timeRangeValue else { return nil }
    let edge = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
    return edge.isFinite && edge > 0 ? edge : nil
  }

  /// Lightweight recovery for involuntary live-edge drift: seek back toward the
  /// edge and re-kick playback, without the full-reload "jump" that
  /// `recoverFromPlaybackStall` causes. Throttled, and escalates to a full reload
  /// only after repeated resyncs fail to hold the edge.
  func triggerLiveEdgeResyncIfAllowed(item: AVPlayerItem, edge: Double) {
    guard !model.isUsingNativeHLS else { return }
    guard !isRecoveringPlayback, !isUserPaused, !isScrubbing else { return }
    let now = Date()
    guard now.timeIntervalSince(lastLiveResyncAt) >= liveResyncCooldownSeconds else { return }
    lastLiveResyncAt = now

    liveResyncAttempts += 1
    if liveResyncAttempts > maxLiveResyncAttempts {
      // Light seeks aren't sticking — fall back to a full reload.
      liveResyncAttempts = 0
      if showLatencyDiagnostics { logDiagnosticsEvent("edge drift -> reload") }
      triggerRecoveryIfAllowed(reason: "edge drift")
      return
    }

    let target = max(edge - targetLiveEdgeSeconds, 0)
    let tolerance = CMTime(seconds: 0.6, preferredTimescale: 600)
    if showLatencyDiagnostics { logDiagnosticsEvent("live resync (edge drift)") }
    recordPlaybackEvent(
      "live_edge_resync_started",
      level: .warning,
      metrics: [
        "edge_seconds": edge,
        "target_seconds": target,
        "gap_seconds": max(edge - CMTimeGetSeconds(item.currentTime()), 0),
      ],
      counters: ["attempt": liveResyncAttempts]
    )
    let telemetrySeek = model.playbackTelemetry.beginSeek(target: target, kind: "live_edge_resync")
    item.seek(
      to: CMTime(seconds: target, preferredTimescale: 600),
      toleranceBefore: tolerance,
      toleranceAfter: tolerance
    ) { [self] finished in
      Task { @MainActor in
        guard model.playbackTelemetry.finishSeek(telemetrySeek, finished: finished,
                                                actual: CMTimeGetSeconds(item.currentTime())) else { return }
        player.playImmediately(atRate: 1.0)
      }
    }
  }

  func samplePlaybackHealth() {
    // On the experimental alternate source (YouTube simulcast) this watchdog's
    // Twitch-tuned recovery — live-edge resync, predictive stability mode, stall
    // reloads — must not run: it seeks the plain alt item backward (accumulating
    // latency) or rebuilds the Twitch pipeline. Leave the alt item to plain
    // AVPlayer so the latency comparison is honest.
    guard !isUsingAltSource, !isVOD else {
      stalledPlaybackSamples = 0
      lastObservedPlaybackTimeSeconds = nil
      liveStallWaitingSince = nil
      softStallSince = nil
      videoDecodeFrozenSince = nil
      return
    }
    guard !isLoading, errorMessage == nil, !isOffline
    else {
      stalledPlaybackSamples = 0
      lastObservedPlaybackTimeSeconds = nil
      liveStallWaitingSince = nil
      softStallSince = nil
      videoDecodeFrozenSince = nil
      return
    }
    // An intentional viewer pause (DVR rewind) holds the playhead in place; that
    // is not a stall, so reset the watchdog counters and bail before they trip.
    // An in-progress scrub holds/repositions the playhead the same way.
    guard shouldPlayAltSource else {
      cancelNativeCatchUp(reason: "playback_intent")
      resetPlaybackHealth()
      return
    }
    if presentConfirmedBroadcastEndIfNeeded() { return }

    // Early, predictive stability trip from the proxy's manifest analysis — acts
    // before the behavioral stall/jump counters below ever fire.
    checkPredictedInstability()

    if player.status == .failed {
      triggerRecoveryIfAllowed(reason: "player failed")
      return
    }
    guard let item = player.currentItem else {
      if didRequestPlayback { triggerRecoveryIfAllowed(reason: "missing player item") }
      stalledPlaybackSamples = 0
      lastObservedPlaybackTimeSeconds = nil
      return
    }

    if item.status == .failed {
      triggerRecoveryIfAllowed(reason: "item failed")
      return
    }
    guard didRequestPlayback else {
      stalledPlaybackSamples = 0
      return
    }
    guard model.startupProgress.hasStarted else {
      if ProcessInfo.processInfo.systemUptime - model.startupProgress.createdAt
        >= startupPlaybackTimeoutSeconds {
        triggerRecoveryIfAllowed(reason: "startup stalled")
      }
      return
    }

    let currentSeconds = CMTimeGetSeconds(item.currentTime())
    guard currentSeconds.isFinite else { return }

    if let last = lastObservedPlaybackTimeSeconds {
      let advanced = currentSeconds - last
      let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
      let stalled = advanced < 0.05 && (waiting || isPlaybackActive)

      if stalled {
        stalledPlaybackSamples += 1
        markDiagnosticsStall(reason: "watchdog")
      } else {
        stalledPlaybackSamples = 0
        diagWasStalled = false
        diagIsFrozen = false
        diagFrozenSince = nil
        // First forward progress of this stream session: anchor the startup-grace
        // window so an immediate stutter trips stability on the very first event.
        if streamPlaybackStartedAt == nil, advanced > 0.05 {
          streamPlaybackStartedAt = Date()
        }
      }

      // An involuntary backward jump (AVPlayer rewinding to refill its buffer) is
      // a strong instability signal. We never seek backward ourselves while
      // chasing live, so any meaningful negative advance here is the source
      // misbehaving — feed it to the stability watchdog alongside stalls.
      if !isVOD, pinnedToLive, advanced <= -diagJumpBackwardThresholdSeconds {
        recordBackwardJumpForStability()
      }

      // Decode-freeze watchdog: the clock just advanced, yet the picture may be
      // frozen (wedged decoder). The playhead/buffer checks above all read green
      // in that state, so consult the video output directly.
      checkVideoDecodeFreeze(item: item, clockAdvanced: advanced)
    }

    guard item === player.currentItem else { return }
    let clockStopped = lastObservedPlaybackTimeSeconds.map { currentSeconds - $0 < 0.05 } ?? false
    if presentConfirmedBroadcastEndIfNeeded(stalled: clockStopped) { return }
    lastObservedPlaybackTimeSeconds = currentSeconds

    let bufferedRecovery = model.nativeBufferedStallRecovery.observe(
      clock: currentSeconds, uptime: ProcessInfo.processInfo.systemUptime, buffer: bufferAheadSeconds(item),
      minimumBuffer: item.preferredForwardBufferDuration,
      waiting: player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
      paused: player.timeControlStatus == .paused,
      allowed: model.isUsingNativeHLS && model.nativeStartupComplete && !model.nativeNeedsRefresh
        && item.status == .readyToPlay && !player.isExternalPlaybackActive
        && !model.playbackTelemetry.isSeekPending)
    switch bufferedRecovery {
    case .resumePaused:
      cancelNativeCatchUp(reason: "unrequested_pause")
      recordPlaybackEvent("native_unrequested_pause_resume", level: .warning,
        flags: ["automatically_waits": player.automaticallyWaitsToMinimizeStalling])
      player.play()
      recordAudioPlaybackState(reason: "after_unrequested_pause_resume")
      return
    case .resume:
      cancelNativeCatchUp(reason: "buffered_resume")
      recordPlaybackEvent("native_buffered_resume_requested", level: .warning,
        metrics: ["buffer_ahead_seconds": bufferAheadSeconds(item) ?? 0])
      player.playImmediately(atRate: 1)
      recordAudioPlaybackState(reason: "after_buffered_resume")
      return
    case .awaitingProgress:
      return
    case .restart:
      recordPlaybackEvent("native_buffered_resume_timed_out", level: .warning)
      recoverNativeHLS(.timeout)
      return
    case .none:
      break
    }

    // Live-edge drift recovery. While following live, AVPlayer can involuntarily
    // rewind the playhead far back inside a large (DVR) seekable window to refill
    // its buffer and then resume *playing forward* from there — which the
    // frozen-playhead heuristic above never catches (the playhead is advancing).
    // The viewer is left tens of seconds behind live, slowly playing, forever.
    // Detect that directly from the edge gap and snap back with a light seek —
    // but NOT while in stability mode, where riding behind the edge is the point.
    if !model.isUsingNativeHLS, !isVOD, pinnedToLive, !isStreamUnstable, let edge = liveSeekableEdgeSeconds(item) {
      let gap = edge - currentSeconds
      if gap.isFinite, gap > liveEdgeResyncThresholdSeconds {
        triggerLiveEdgeResyncIfAllowed(item: item, edge: edge)
      } else if gap.isFinite, gap <= targetLiveEdgeSeconds + 6 {
        // Back near the edge — clear the escalation counter.
        liveResyncAttempts = 0
      }
    }

    // Hard stall = AVPlayer parked waiting on a drained/unfillable buffer. Used
    // both by the end-of-stream detection below and the reload recovery further
    // down, so compute it once here.
    let isHardStallSignal =
      player.timeControlStatus == .waitingToPlayAtSpecifiedRate
      && (item.isPlaybackBufferEmpty || !item.isPlaybackLikelyToKeepUp)

    // A frozen playlist can also be a connection failure or an expired timeline
    // after suspension. Check Twitch, then reload if it is live or unknown.
    // Buffered DVR playback is left alone even if the broadcast has ended.
    let frozenFor = mon.observeLiveEdge(liveSeekableEdgeSeconds(item), at: Date())
    if frozenFor >= endOfStreamEdgeFrozenSeconds, (bufferAheadSeconds(item) ?? 0) < 1 {
      triggerRecoveryIfAllowed(reason: "frozen live edge")
      return
    }

    if stalledPlaybackSamples >= stalledPlaybackThresholdSamples,
      isHardStallSignal,
      let frozenSince = diagFrozenSince,
      Date().timeIntervalSince(frozenSince) >= hardStallRecoverySeconds
    {
      triggerRecoveryIfAllowed(reason: "hard stall")
    }

    // Soft-stall deadlock recovery. AVPlayer parks in
    // `.waitingToPlayAtSpecifiedRate` while it actually holds a healthy forward
    // buffer (it is "likely to keep up" and the buffer isn't empty) — the
    // `evaluatingBufferingRate` / `toMinimizeStalls` pathology. Nothing restarts
    // it on its own: the adaptive-rate controller only re-issues a play command
    // when the target rate changes, and here it stays 1.0×, so the playhead creeps
    // and behind-live grows without bound while no buffer-empty hard-stall path
    // applies. Kick it with playImmediately (which bypasses AVPlayer's buffering-
    // rate evaluation and plays the buffered media at once); escalate to a reload
    // if the kicks won't take. Mutually exclusive with isHardStallSignal by
    // construction (that requires an empty/not-likely-to-keep-up buffer).
    let isSoftStallSignal =
      player.timeControlStatus == .waitingToPlayAtSpecifiedRate
      && !item.isPlaybackBufferEmpty
      && item.isPlaybackLikelyToKeepUp
      && (bufferAheadSeconds(item) ?? 0) >= softStallBufferFloorSeconds
    if isSoftStallSignal {
      let now = Date()
      if softStallSince == nil { softStallSince = now }
      let stuckFor = now.timeIntervalSince(softStallSince ?? now)
      if stuckFor >= softStallReloadSeconds {
        triggerRecoveryIfAllowed(reason: "soft stall deadlock")
        softStallSince = nil
        lastSoftStallNudgeAt = Date.distantPast
      } else if stuckFor >= softStallNudgeSeconds,
        now.timeIntervalSince(lastSoftStallNudgeAt) >= playbackWatchdogIntervalSeconds
      {
        lastSoftStallNudgeAt = now
        player.playImmediately(atRate: desiredLivePlaybackRate(policy: activeLivePlaybackPolicy))
        recordPlaybackEvent(
          "playback_nudged",
          level: .warning,
          attributes: ["reason": "soft_stall_deadlock"],
          metrics: [
            "stuck_seconds": stuckFor,
            "buffer_ahead_seconds": bufferAheadSeconds(item) ?? -1,
          ]
        )
        if showLatencyDiagnostics {
          let buf = bufferAheadSeconds(item).map { diagFormat($0, decimals: 1) } ?? "—"
          logDiagnosticsEvent("soft-stall nudge (buf \(buf)s)")
        }
      }
    } else {
      softStallSince = nil
    }

    // Buffer-agnostic frozen-playhead failsafe. AVPlayer can park
    // `.waitingToPlayAtSpecifiedRate` (reason `toMinimizeStalls`) while reporting
    // the buffer non-empty *and* likely to keep up — so `isHardStallSignal` is
    // false — yet our forward-buffer reading is unknown or below the soft floor,
    // so `isSoftStallSignal` is false too. The playhead just freezes and neither
    // recovery arm fires (observed as a 30-45s freeze with `Reloads: 0`). Catch
    // that gap fast: a cheap playImmediately nudge first, escalating to a reload.
    // Gated to a still-advancing live edge so an ended broadcast (frozen edge) is
    // left to the offline-detection paths instead of being reload-looped.
    let isFrozenWaitDeadlock =
      !isVOD && pinnedToLive
      && !isHardStallSignal && !isSoftStallSignal
      && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
      && liveEdgeFrozenSince == nil
    if isFrozenWaitDeadlock, let frozenSince = diagFrozenSince {
      let now = Date()
      let frozenFor = now.timeIntervalSince(frozenSince)
      if frozenFor >= frozenPlayheadReloadSeconds {
        triggerRecoveryIfAllowed(reason: "frozen playhead")
        lastFrozenPlayheadNudgeAt = Date.distantPast
      } else if frozenFor >= frozenPlayheadNudgeSeconds,
        now.timeIntervalSince(lastFrozenPlayheadNudgeAt) >= playbackWatchdogIntervalSeconds
      {
        lastFrozenPlayheadNudgeAt = now
        player.playImmediately(atRate: desiredLivePlaybackRate(policy: activeLivePlaybackPolicy))
        recordPlaybackEvent(
          "playback_nudged",
          level: .warning,
          attributes: ["reason": "frozen_playhead"],
          metrics: [
            "frozen_seconds": frozenFor,
            "buffer_ahead_seconds": bufferAheadSeconds(item) ?? -1,
          ]
        )
        if showLatencyDiagnostics {
          let buf = bufferAheadSeconds(item).map { diagFormat($0, decimals: 1) } ?? "—"
          logDiagnosticsEvent("frozen nudge (buf \(buf)s)")
        }
      }
    } else {
      lastFrozenPlayheadNudgeAt = Date.distantPast
    }

    // Authoritative end-of-stream detection. The reload-recovery path above is
    // slow and tied to a frozen-playhead heuristic that the once-per-second
    // diagnostics sampler can reset, so an ended broadcast could sit on a frozen
    // last frame indefinitely. Independently, once the player has been unable to
    // play (waiting on a starved buffer) for a few seconds, ask Twitch whether
    // the channel is still live and switch to the offline empty state if not.
    // `.live`/`.unknown` are no-ops, so a transient buffer dip never trips it.
    if isHardStallSignal {
      let now = Date()
      if liveStallWaitingSince == nil { liveStallWaitingSince = now }
      if let since = liveStallWaitingSince,
        now.timeIntervalSince(since) >= offlineProbeStallSeconds
      {
        probeOfflineIfStreamEnded()
      }
    } else {
      liveStallWaitingSince = nil
    }
  }

  /// Authoritatively checks whether the channel is still live and, if it has
  /// gone offline, switches into the offline empty state. Rate-limited and
  /// single-flight so the 2s watchdog (or a play-to-end notification) can call
  /// it freely. Only a definitive `.offline` acts; `.live`/`.unknown` are
  /// ignored so transient network hiccups never surface a false offline screen.
  func probeOfflineIfStreamEnded(allowMissingItem: Bool = false) {
    let item = player.currentItem
    guard !isLoading, !isOffline, !isVOD, !isUsingAltSource, !isRecoveringPlayback,
      shouldPlayAltSource, item != nil || allowMissingItem,
      let generation = mon.beginOfflineProbe(at: Date(), cooldown: offlineProbeCooldownSeconds)
    else { return }
    let channel = activeChannel
    let target = currentLiveTarget
    let sessionID = model.playbackTelemetry.sessionID
    model.offlineProbeTask = Task { @MainActor in
      let status = await loadCurrentStreamStatus(channel)
      guard !Task.isCancelled, mon.finishOfflineProbe(generation: generation) else { return }
      model.offlineProbeTask = nil
      guard !isLoading, !isOffline, !isVOD, !isUsingAltSource, shouldPlayAltSource,
        channel == activeChannel, target == currentLiveTarget, sessionID == model.playbackTelemetry.sessionID,
        item === player.currentItem
      else { return }
      recordPlaybackEvent(
        "stream_status_checked",
        attributes: ["status": status.rawValue, "reason": "offline_probe"]
      )
      if status == .offline {
        let atEdge = item.flatMap { item in
          liveSeekableEdgeSeconds(item).map { $0 - item.currentTime().seconds <= 0.15 }
        } ?? false
        guard BroadcastEndPolicy.shouldPresentOffline(
          playbackAllowed: shouldPlayAltSource, hasItem: item != nil,
          terminalFailure: errorMessage != nil || item?.status == .failed || player.status == .failed,
          atLiveEdge: pinnedToLive || atEdge, bufferAhead: bufferAheadSeconds(item),
          stalled: player.timeControlStatus != .playing || liveStallWaitingSince != nil, reachedEnd: false)
        else { return }
        if showLatencyDiagnostics { logDiagnosticsEvent("offline confirmed (stream ended)") }
        presentOfflineState()
      }
    }
  }

  func recoverFromPlaybackStall(reason: String) async {
    guard !isRecoveringPlayback, !isOffline, !isLoading, !isVOD, !isUsingAltSource,
      shouldPlayAltSource else { return }
    cancelNativeCatchUp(reason: "recovery")
    if model.isUsingNativeHLS, currentSourceURL != nil {
      guard pinnedToLive, !isUserPaused, !isScrubbing else { return }
      recordPlaybackEvent("native_live_recovery", level: .warning, attributes: ["reason": reason])
      recoverNativeHLS(.unavailable)
      return
    }
    guard let item = player.currentItem else {
      await load(maxAttempts: 2, reason: reason)
      return
    }
    model.offlineProbeTask?.cancel()
    model.offlineProbeTask = nil
    mon.offlineProbeInFlight = false
    let generation = mon.healthGeneration
    let channel = activeChannel
    let sourceGeneration = model.altRecovery.generation
    recordPlaybackTelemetrySnapshot()
    let recoverySessionID = model.playbackTelemetry.sessionID
    let recoveryStartedAt = ProcessInfo.processInfo.systemUptime
    let recoveryID = UUID().uuidString
    isRecoveringPlayback = true
    recordPlaybackEvent(
      "recovery_started",
      level: .warning,
      attributes: ["reason": reason, "recovery_id": recoveryID]
    )
    defer {
      if recoverySessionID == model.playbackTelemetry.sessionID {
        if generation == mon.healthGeneration { isRecoveringPlayback = false }
        recordPlaybackEvent(
          "recovery_completed",
          attributes: [
            "reason": reason, "recovery_id": recoveryID,
            "outcome": isOffline ? "offline" : (errorMessage != nil ? "load_failed" : "load_returned"),
          ],
          metrics: ["duration_seconds": ProcessInfo.processInfo.systemUptime - recoveryStartedAt]
        )
        recordPlaybackTelemetrySnapshot()
      }
    }
    // Before blindly reloading (which can loop forever on a frozen last frame
    // once a broadcast ends), authoritatively check whether the channel is still
    // live. Only act on a definitive `.offline`; `.live`/`.unknown` fall through
    // to the normal reload-based recovery for genuine transient stalls.
    let liveStatus = await loadCurrentStreamStatus(channel)
    guard !Task.isCancelled, recoverySessionID == model.playbackTelemetry.sessionID,
      generation == mon.healthGeneration, sourceGeneration == model.altRecovery.generation,
      channel == activeChannel, item === player.currentItem,
      !isUsingAltSource, !isVOD, shouldPlayAltSource else { return }
    recordPlaybackEvent(
      "stream_status_checked",
      attributes: ["status": liveStatus.rawValue, "reason": reason]
    )
    if liveStatus == .offline {
      recordPlaybackEvent(
        "recovery_aborted",
        attributes: ["reason": reason, "cause": "stream_offline"]
      )
      presentOfflineState()
      return
    }

    if lowLatencyProxyEnabled {
      // Hard-stall failsafe: if low-latency mode reaches a confirmed hard stall,
      // automatically drop back to the stable non-proxy path before reloading.
      suppressLowLatencyToggleReload = true
      lowLatencyProxyEnabled = false
      preferredQuality = "Auto"
      if showLatencyDiagnostics {
        logDiagnosticsEvent("failsafe: low-latency OFF")
      }
    }

    diagReloadCount += 1
    if showLatencyDiagnostics { logDiagnosticsEvent("reload (\(reason))") }
    recordPlaybackEvent(
      "pipeline_reload_started",
      level: .warning,
      attributes: ["reason": reason],
      counters: ["reload_count": diagReloadCount]
    )
    // A reload restarts the timeline, so clear the jump baseline to avoid
    // counting the discontinuity as a playhead jump.
    diagLastPlayheadSeconds = nil
    diagLastSampleAt = nil
    await load(maxAttempts: 2, reason: reason)
  }

  // MARK: - Offline empty state

  func handleBroadcastStatus(_ update: CreatorBroadcastStatus?) {
    guard let update, update.target == currentLiveTarget, !isVOD, !isUsingAltSource else { return }
    recordPlaybackEvent("broadcast_status_updated",
      attributes: ["status": update.status.rawValue, "reason": update.reason])
    if update.status == .offline { _ = presentConfirmedBroadcastEndIfNeeded() }
  }

  @discardableResult
  func presentConfirmedBroadcastEndIfNeeded(
    stalled: Bool = false, terminalFailure: Bool = false, reachedEnd: Bool = false
  ) -> Bool {
    guard !isOffline, !isVOD, !isUsingAltSource, !isFollowingOutgoingRaid,
      let update = model.creatorSession.twitchBroadcastStatus,
      update.target == currentLiveTarget, update.status == .offline else { return false }
    let item = player.currentItem
    let atEdge = item.flatMap { item in
      liveSeekableEdgeSeconds(item).map { $0 - item.currentTime().seconds <= 0.15 }
    } ?? false
    guard BroadcastEndPolicy.shouldPresentOffline(
      playbackAllowed: shouldPlayAltSource, hasItem: item != nil,
      terminalFailure: terminalFailure || errorMessage != nil || item?.status == .failed || player.status == .failed,
      atLiveEdge: pinnedToLive || atEdge, bufferAhead: bufferAheadSeconds(item),
      stalled: stalled || (!isLoading && player.timeControlStatus != .playing), reachedEnd: reachedEnd)
    else { return false }
    presentOfflineState()
    return true
  }

  /// Switches the player into the clean "offline / stream ended" empty state.
  /// Tears down the live machinery and drops the current item so the frozen last
  /// frame is replaced by the empty-state backdrop.
  /// True while an outgoing raid is pending or its auto-follow countdown is
  /// running. A channel ends its stream the moment it raids, so the offline
  /// empty state must never pre-empt the raid banner during this window.
  var isFollowingOutgoingRaid: Bool {
    outgoingRaid != nil || eventSub.pendingOutgoingRaid != nil
  }

  func presentOfflineState() {
    // Never flash "OFFLINE" while a raid is in flight — the raid banner and its
    // auto-follow take precedence over the offline empty state.
    guard !isFollowingOutgoingRaid else { return }
    recordPlaybackEvent("offline_state_presented", level: .warning)
    resetAltSourceWork()
    cancelNativeStartup()
    cancelNativeCatchUp(reason: "broadcast_ended")
    model.nativeRefreshTask?.cancel()
    model.nativeRefreshTask = nil
    model.fallbackRestoreTask?.cancel()
    model.fallbackRestoreTask = nil
    model.nativeGeneration = UUID()
    model.nativeNeedsRefresh = false
    model.nativeFallbackReason = nil
    model.nativeHLS?.stop()
    model.nativeHLS = nil
    stopPlaybackWatchdog()
    stopLatencyMonitor()
    audioLevelMonitor.stop()
    player.pause()
    replacePlaybackItem(with: nil)
    currentSourceURL = nil
    isRecoveringPlayback = false
    hideTask?.cancel()
    showControls = false
    showChatSettings = false
    isLoading = false
    errorMessage = nil
    isOffline = true
    if !isMultiviewCompact { focus = .offlineViewChannel }
  }

  /// Exponential moving average of the raw latency estimate so the on-screen
  /// number is stable instead of flickering between samples. Snaps directly on
  /// large jumps (e.g. after a re-snap) rather than crawling toward the new value.
  func updateSmoothedLatency() {
    guard isPlaybackActive, let raw = rawLatencySeconds else {
      smoothedLatencySeconds = nil
      latencySampleCount = 0
      latencyStableCount = 0
      latencyOutlierStreak = 0
      return
    }
    guard let prev = smoothedLatencySeconds else {
      smoothedLatencySeconds = raw
      latencySampleCount = 1
      latencyStableCount = 0
      latencyOutlierStreak = 0
      return
    }

    // Reject a single wildly-deviating sample (e.g. a momentarily stale
    // PROGRAM-DATE-TIME right after a seek, which can read hundreds of seconds)
    // until it is corroborated by another sample, so a transient spike never
    // flashes on screen. A genuine large change (a real deep rewind) persists and
    // is accepted on the next tick.
    if abs(raw - prev) >= latencyOutlierSeconds {
      latencyOutlierStreak += 1
      if latencyOutlierStreak < latencyOutlierConfirmSamples {
        return
      }
    } else {
      latencyOutlierStreak = 0
    }

    let next: Double
    if abs(raw - prev) >= 3 {
      next = raw
    } else {
      next = prev * 0.6 + raw * 0.4
    }
    smoothedLatencySeconds = next
    latencySampleCount += 1
    if abs(next - prev) <= latencyStableDeltaSeconds {
      latencyStableCount += 1
    } else {
      latencyStableCount = 0
    }
  }

  func updateLatencyMetrics() {
    guard let item = player.currentItem else {
      wallClockLatencySeconds = nil
      liveEdgeLatencySeconds = nil
      isPlaybackActive = false
      wallClockLowConfidenceStreak = 0
      lastPlaybackDateSample = nil
      lastPlaybackTimeSampleSeconds = nil
      mon.playbackDateContinuity = PlaybackDateContinuity()
      return
    }

    let status = player.timeControlStatus
    model.startupProgress.observe(
      clock: CMTimeGetSeconds(item.currentTime()),
      isPlaying: status == .playing,
      now: ProcessInfo.processInfo.systemUptime
    )
    if model.isUsingNativeHLS, model.startupProgress.hasStarted {
      item.automaticallyPreservesTimeOffsetFromLive = false
    }
    let hasSeekableRange = item.seekableTimeRanges.last?.timeRangeValue != nil
    let currentSeconds = CMTimeGetSeconds(item.currentTime())
    let hasAdvancedTime = currentSeconds.isFinite && currentSeconds > 0

    // Treat waiting/buffering as active once playback has been requested.
    isPlaybackActive =
      status == .playing
      || (didRequestPlayback && status == .waitingToPlayAtSpecifiedRate)
      || hasSeekableRange
      || hasAdvancedTime

    if !isPlaybackActive {
      wallClockLatencySeconds = nil
      liveEdgeLatencySeconds = nil
    }

    if let playbackDate = item.currentDate() {
      let wallClock = Date().timeIntervalSince(playbackDate)
      let playbackSeconds = CMTimeGetSeconds(item.currentTime())
      var mappingConsistent = true

      if let lastDate = lastPlaybackDateSample,
        let lastPlaybackSeconds = lastPlaybackTimeSampleSeconds,
        playbackSeconds.isFinite,
        lastPlaybackSeconds.isFinite
      {
        let playbackAdvance = playbackSeconds - lastPlaybackSeconds
        let dateAdvance = playbackDate.timeIntervalSince(lastDate)

        mappingConsistent = mon.playbackDateContinuity.accepts(
          previousDate: lastDate, previousClock: lastPlaybackSeconds,
          date: playbackDate, clock: playbackSeconds)
        if !mappingConsistent {
          wallClockLowConfidenceStreak = wallClockUnavailableSamples
        } else if playbackAdvance >= wallClockStalePlaybackAdvanceThresholdSeconds,
          abs(dateAdvance) <= wallClockStaleDateDeltaEpsilonSeconds
        {
          wallClockLowConfidenceStreak += 1
        } else if wallClockLowConfidenceStreak > 0, playbackAdvance > 0.2 {
          wallClockLowConfidenceStreak -= 1
        }
      }

      if mappingConsistent {
        lastPlaybackDateSample = playbackDate
        if playbackSeconds.isFinite { lastPlaybackTimeSampleSeconds = playbackSeconds }
      }

      let hasValidWallClock = wallClock.isFinite && wallClock >= 0
      let hasReliableWallClock =
        hasValidWallClock
        && wallClockLowConfidenceStreak < wallClockUnavailableSamples

      if hasReliableWallClock {
        wallClockLatencySeconds = wallClock
      } else if !hasValidWallClock || !mappingConsistent {
        wallClockLatencySeconds = nil
      } else {
        // Wall-clock telemetry appears stale. Keep the last reliable
        // value instead of counting up forever.
      }
    } else {
      wallClockLatencySeconds = nil
      wallClockLowConfidenceStreak = 0
      lastPlaybackDateSample = nil
      lastPlaybackTimeSampleSeconds = nil
      mon.playbackDateContinuity = PlaybackDateContinuity()
    }

    if let range = item.seekableTimeRanges.last?.timeRangeValue {
      let liveEdge = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
      let current = CMTimeGetSeconds(item.currentTime())
      if liveEdge.isFinite, current.isFinite, liveEdge > 0 {
        let liveEdgeLatencyRaw = max(0, liveEdge - current)
        if liveEdgeLatencyRaw <= edgeLatencyUnavailableEpsilonSeconds {
          edgeLatencyLowConfidenceStreak += 1
        } else {
          edgeLatencyLowConfidenceStreak = 0
        }

        let liveEdgeLatency: Double? =
          edgeLatencyLowConfidenceStreak >= edgeLatencyUnavailableSamples
          ? nil
          : liveEdgeLatencyRaw
        liveEdgeLatencySeconds = liveEdgeLatency
        applyLiveLatencyCorrection()
      } else {
        liveEdgeLatencySeconds = nil
        edgeLatencyLowConfidenceStreak = 0
      }
    } else {
      liveEdgeLatencySeconds = nil
      edgeLatencyLowConfidenceStreak = 0
      applyLiveLatencyCorrection()
    }
  }

  /// Forward buffer headroom in seconds (how much playable media sits ahead of the
  /// playhead in the range currently being played), or `nil` when unknown.
  func bufferAheadSeconds(_ item: AVPlayerItem?) -> Double? {
    guard let item else { return nil }
    let current = CMTimeGetSeconds(item.currentTime())
    guard current.isFinite else { return nil }
    for value in item.loadedTimeRanges {
      let range = value.timeRangeValue
      let start = CMTimeGetSeconds(range.start)
      let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
      if start.isFinite, end.isFinite, current >= start - 0.5, current <= end + 0.5 {
        return max(0, end - current)
      }
    }
    return nil
  }

  /// Bidirectional adaptive playback-rate control for live, driven by buffer
  /// occupancy (the standard low-latency technique — cf. dash.js `liveCatchup`).
  /// Two arms, anti-stall first:
  ///   • Anti-stall — as the forward buffer drains under the policy floor, ease the
  ///     rate down toward `minPlaybackRate` (~0.90×). Playing slightly slow buys the
  ///     buffer time to refill, so a transient dip is absorbed instead of becoming a
  ///     hard stall (and AVPlayer's jarring "waiting toMinimizeStalls" rebuffer).
  ///   • Catch-up — only when there is healthy buffer headroom *and* we have drifted
  ///     behind the live edge, nudge slightly above 1.0× to drift back. Never used
  ///     to reduce quality, and never while starved.
  /// Returns 1.0× otherwise. A few percent either side of 1.0 is inaudible with
  /// pitch correction (`audioTimePitchAlgorithm`).
  func desiredLivePlaybackRate(policy: LivePlaybackPolicy) -> Float {
    if policy.minPlaybackRate < 1.0,
      let buffer = bufferAheadSeconds(player.currentItem),
      buffer < policy.slowdownBufferFloorSeconds {
      let floor = max(policy.slowdownBufferFloorSeconds, 0.001)
      let fraction = Float(max(0, min(1, buffer / floor)))
      return policy.minPlaybackRate + (1.0 - policy.minPlaybackRate) * fraction
    }

    // Catch-up chases the live edge, so it must only run while the viewer is
    // actually following it. Off the edge — a deliberate rewind, or a resume
    // that came back behind the broadcast — the gap is where the viewer wants
    // to be, and creeping them forward at 1.12× would silently erase it over
    // the next few minutes. The anti-stall arm above stays unconditional.
    if policy.enablesGentleCatchUp, pinnedToLive,
      let gap = liveEdgeLatencySeconds, gap > policy.catchUpThresholdSeconds,
      let buffer = bufferAheadSeconds(player.currentItem),
      buffer > policy.catchUpHealthyBufferSeconds {
      // Proportional catch-up: the further past the target edge gap we are, the
      // faster we chase (capped). Eases back toward 1.0 as we approach the target.
      let excess = Float(gap - policy.catchUpThresholdSeconds)
      let rate = 1.0 + policy.catchUpRampPerSecond * excess
      return min(policy.maxCatchUpRate, rate)
    }

    return 1.0
  }

  /// Applies the adaptive live playback rate without fighting an intentional pause
  /// or an in-progress scrub.
  func applyLiveLatencyCorrection() {
    guard !model.isUsingNativeHLS else { return }
    guard isPlaybackActive else { return }
    guard !isVOD, model.startupProgress.allowsRateAdjustment(
      isPlaying: player.timeControlStatus == .playing,
      isLoading: isLoading,
      shouldPlay: shouldPlayAltSource
    ) else { return }
    // The adaptive-rate controller is tuned for the proxied Twitch path. On an
    // alternate source (e.g. a YouTube simulcast) leave the rate at 1.0 so the
    // latency comparison reflects plain AVPlayer behavior, not Twitch chasing.
    guard !isUsingAltSource else { return }

    let previousRate = player.rate
    let targetRate = desiredLivePlaybackRate(policy: activeLivePlaybackPolicy)
    guard abs(previousRate - targetRate) > 0.01 else { return }
    player.rate = targetRate
    recordPlaybackEvent(
      "playback_rate_changed",
      attributes: [
        "reason":
          targetRate < 0.99 ? "buffer_protection"
          : (targetRate > 1.0 ? "live_catch_up" : "normal"),
      ],
      metrics: [
        "previous_rate": Double(previousRate),
        "target_rate": Double(targetRate),
        "buffer_ahead_seconds": bufferAheadSeconds(player.currentItem) ?? -1,
        "live_edge_gap_seconds": liveEdgeLatencySeconds ?? -1,
      ]
    )

    // Log only when an arm engages/releases (crosses the 1.0 boundary), not on
    // every small ramp step, so the event log stays readable.
    if showLatencyDiagnostics {
      let buffer = bufferAheadSeconds(player.currentItem).map { diagFormat($0, decimals: 1) } ?? "—"
      if previousRate >= 0.99, targetRate < 0.99 {
        logDiagnosticsEvent("slow-down \(diagFormat(Double(targetRate), decimals: 2))× (buf \(buffer)s)")
      } else if previousRate <= 1.0, targetRate > 1.0 {
        logDiagnosticsEvent("catch-up \(diagFormat(Double(targetRate), decimals: 2))× (buf \(buffer)s)")
      } else if previousRate < 0.99, targetRate >= 0.99 {
        logDiagnosticsEvent("rate normal (buf \(buffer)s)")
      }
    }
  }

  func refreshChannelMetadata() async {
    let sessionID = model.playbackTelemetry.sessionID
    let target = currentLiveTarget
    let creatorGeneration = model.creatorSession.generation
    if target.platform == .kick {
      do {
        let channel = try await KickPlaybackService.channel(target.channel)
        guard !Task.isCancelled, target == currentLiveTarget,
          sessionID == model.playbackTelemetry.sessionID else { return }
        channelDisplayName = channel.displayName
        channelAvatarURL = channel.imageURL
        if !isVOD { streamTitle = channel.title }
        model.channelStreamStartedAt = channel.startedAt
      } catch {
        guard !Task.isCancelled, target == currentLiveTarget else { return }
        recordPlaybackEvent("channel_metadata_unavailable", level: .warning,
          attributes: PlaybackTelemetryRecorder.errorAttributes(error))
      }
      return
    }
    guard let login = target.platform == .youtube ? model.creatorSession.twitchChannel : target.channel else { return }
    let metadata = await model.loadChannelMetadata(login)
    guard !Task.isCancelled, creatorGeneration == model.creatorSession.generation,
      sessionID == model.playbackTelemetry.sessionID, target == currentLiveTarget else { return }
    guard let metadata else {
      recordPlaybackEvent("channel_metadata_unavailable", level: .warning)
      channelDisplayName = login
      channelAvatarURL = nil
      model.channelStreamStartedAt = nil
      return
    }
    channelDisplayName = metadata.displayName
    channelAvatarURL = metadata.profileImageURL
    model.channelStreamStartedAt = metadata.streamStartedAt
    // VOD mode keeps the broadcast's own title; only the live player adopts the
    // channel's current stream title here.
    if !isVOD {
      streamTitle = metadata.title
      // Seed the live viewer badge so a number shows immediately; Hermes pubsub
      // takes over with live updates and ignores this seed once it arrives.
      if model.creatorSession.twitchChannel == login { hermes.seedViewerCount(metadata.viewersCount) }
    }
  }

  func setIdleTimer(disabled: Bool) {
    guard model.multiviewContext == nil else { return }
    UIApplication.shared.isIdleTimerDisabled = disabled
  }
}
