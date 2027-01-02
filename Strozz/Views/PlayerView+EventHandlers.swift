import AVKit
import SwiftUI

// Lifecycle and event handlers for the player, factored out of `PlayerView.body`
// so that property stays a short pipeline and each handler group remains a small
// expression the Swift type-checker can solve quickly (one combined modifier
// chain exceeds its budget). Every method applies one cohesive set of modifiers
// to the passed-in content, in the same order as the original single chain.
extension PlayerView {
  func handleCreatorGenerationChange() {
    model.resetChatReading()
    chatDraft = ""
    model.chatSendError = nil
    guard isUsingAltSource, model.creatorSession.isActive else { return }
    if model.creatorSession.sources?.youtube != nil {
      Task { await switchToAltYouTubeSource() }
    } else {
      resetAltSourceWork()
      isUsingAltSource = false
      altYouTubeMasterURL = nil
      altSourceStatus = nil
      startLatencyMonitor()
      startRateController()
      startPlaybackWatchdog()
    }
  }

  /// Incoming/outgoing raid banners and sleep-mode state transitions
  /// (channel-offline auto-sleep and the "still watching" focus pull).
  func raidAndSleepBannerHandlers(_ content: some View) -> some View {
    content
    .onChange(of: model.creatorSession.twitchBroadcastStatus) { _, update in
      handleBroadcastStatus(update)
    }
    .onChange(of: chat.pendingRaid) { _, newRaid in
      // Incoming raids (someone raiding the channel you're watching) are purely
      // informational: show a passive banner and auto-dismiss it. We never steal
      // focus or offer to "follow", because following would take you away from
      // the channel that is actually being raided.
      guard let newRaid else {
        incomingRaidAvatarURL = nil
        return
      }
      // Filter out raids too small to matter for the size of the channel you're
      // on (e.g. a 1-viewer raid into a 250k-viewer stream): drop them silently.
      guard shouldShowIncomingRaid(newRaid) else {
        chat.pendingRaid = nil
        return
      }
      // Resolve the raider's channel avatar so the banner can show who's raiding,
      // mirroring the go-live toast. Best-effort: the banner renders immediately
      // with a placeholder and fills in the icon once it arrives.
      incomingRaidAvatarURL = nil
      Task {
        guard let metadata = await PlaybackService.channelMetadata(for: newRaid.login) else { return }
        guard chat.pendingRaid?.login == newRaid.login else { return }
        incomingRaidAvatarURL = metadata.profileImageURL
      }
      raidBannerDismissTask?.cancel()
      raidBannerDismissTask = Task {
        try? await Task.sleep(for: .seconds(12))
        guard !Task.isCancelled else { return }
        withAnimation { chat.pendingRaid = nil }
      }
    }
    .onChange(of: eventSub.pendingOutgoingRaid) { _, newRaid in
      // Outgoing raids (the channel you're watching raiding someone else):
      // mirror Twitch's native behavior and follow by default, but give a brief
      // cancelable window first.
      guard let newRaid, model.livePlatform == .twitch, !isUsingAltSource else { return }
      beginOutgoingRaidFollow(newRaid)
    }
    .onChange(of: goLive?.pending) { _, pending in
      // The bottom "just went live" banner owns focus while it's up (`.goLiveWatch`).
      // When it dismisses (auto-timeout, or after Watch advances the queue to nil),
      // hand focus back to the video so it isn't left on a vanished button. The
      // Watch path also lands on `.video` via followRaid; this covers the timeout.
      if pending == nil, focus == .goLiveWatch {
        focus = .video
      }
    }
    .onChange(of: isOffline) { _, offline in
      // "End of current stream" sleep mode: when the channel goes offline, let
      // the device sleep (the offline empty-state is already shown, so no extra
      // overlay is needed).
      guard offline, sleepUntilStreamEnds else { return }
      sleepUntilStreamEnds = false
      sleepSelectionIndex = 0
      sleepRemainingSeconds = nil
      setIdleTimer(disabled: false)
    }
    .onChange(of: showStillWatching) { _, showing in
      // Pull focus to the "Keep watching" button so an awake viewer can dismiss
      // the pending sleep with a single press. Cancel the quality menu's focus
      // recovery first so it can't yank focus back to the quality button (this
      // matters when a short test timer surfaces the banner right as the menu
      // is still closing).
      if showing {
        focusRecoveryTask?.cancel()
        focus = .sleepKeepWatching
      }
    }
  }

  /// Player start/stop lifecycle: initial VOD/live load, appear/disappear
  /// setup and teardown, and stall / end-of-stream recovery.
  func playbackLifecycleHandlers(_ content: some View) -> some View {
    let lifecycle = content
    .task(id: isMultiviewCompact) {
      guard !isMultiviewCompact else { return }
      await monitorWatchRewards()
    }
    .task(id: failedPaneTarget) {
      await monitorFailedPane()
    }
    .task(id: MultiviewLoadRequest(reloadID: model.multiviewContext?.reloadID, browsing: isMultiviewBrowsing)) {
      if isMultiviewBrowsing {
        suspendMultiviewForBrowsing()
        return
      }
      if activeChannel.isEmpty { activeChannel = channel }
      initializeLiveSource()
      if resumeMultiviewAfterBrowsingIfNeeded() { return }
      if model.multiviewContext == nil {
        migrateNativeLiveProfile()
        UserDefaults.standard.set(true, forKey: PersistenceKey.nativePlaybackDefaultApplied)
      }
      if isVOD {
        beginPlaybackTelemetry()
        await startVOD()
      } else {
        // Don't toast the channel we're already watching.
        if !isMultiviewCompact { goLive?.suppressedLogin = activeChannel }
        resetDiagnostics()
        beginPlaybackTelemetry()
        configurePlayerForLive()
        if !isMultiviewCompact {
          connectCurrentLiveChat()
        }
        model.channelMetadataTask?.cancel()
        model.channelMetadataTask = Task { await refreshChannelMetadata() }
        if model.multiviewContext == nil { model.prepareOpeningAudio() }
        await loadInitialSource()
      }
      if !isMultiviewCompact { focus = .video }
    }
    .onChange(of: isMultiviewBrowsing) { _, browsing in
      if !browsing, !isMultiviewCompact { trackpad.start() }
    }
    .onAppear {
      setIdleTimer(disabled: true)
      if !isMultiviewCompact { trackpad.start() }
    }
    #if DEBUG && targetEnvironment(simulator)
    .onChange(of: model.nativeStartupComplete) { _, complete in
      guard complete, !didInjectAudioInterruption,
        ProcessInfo.processInfo.environment["STROZZ_UI_AUDIO_INTERRUPTION"] == "1" else { return }
      didInjectAudioInterruption = true
      NotificationCenter.default.post(name: AVAudioSession.interruptionNotification,
        object: AVAudioSession.sharedInstance(), userInfo: [
          AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
        ])
    }
    #endif
    .onChange(of: isMultiviewCompact) { _, _ in updateMultiviewPresentation() }
    .onChange(of: model.creatorSession.sources) { _, _ in
      synchronizeCreatorServices()
      applyExperimentalYouTubeSettings()
      applyExperimentalKickSettings()
    }
    .task(id: model.creatorSession.generation.uuidString + (model.creatorSession.sources?.youtube ?? "")) {
      await refreshYouTubeSourceAvailability()
    }
    .onChange(of: model.creatorSession.generation) { _, _ in
      handleCreatorGenerationChange()
    }

    .onChange(of: model.multiviewContext?.focusRequest) { _, _ in
      guard !isMultiviewCompact else { return }
      pendingControlFocus = .quality
      requestMultiviewFocus(showControls ? lastControlFocus : .video)
    }
    .onChange(of: model.multiviewContext?.qualityTier) { _, _ in applyMultiviewBudget() }

    let audio = lifecycle
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereLostNotification)
      .receive(on: RunLoop.main)) { _ in
      handleMediaServicesLost()
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
      .receive(on: RunLoop.main)) { _ in
      handleMediaServicesReset()
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
      .receive(on: RunLoop.main)) { notification in
      handleAudioInterruption(notification)
    }
    .onReceive(NotificationCenter.default.publisher(for: PlaybackAudioSession.audiblePlayerActivated)
      .receive(on: RunLoop.main)) { _ in
      resumeMutedPaneAfterAudioActivation()
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
      .receive(on: RunLoop.main)) { notification in
      let previous = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
      model.routeResumeTask?.cancel()
      if (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
        == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
        previous?.outputs.contains(where: { $0.portType == .bluetoothA2DP }) == true {
        scheduleBluetoothDisconnectResume()
      }
      recordPlaybackEvent("audio_route_changed", attributes: [
        "previous_audio_output_ports": previous?.outputs.map(\.portType.rawValue).joined(separator: ",") ?? "unknown",
        "audio_output_ports": AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ","),
      ], counters: [
        "reason": (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.intValue ?? -1
      ])
      recordAudioPlaybackState(reason: "route_changed")
      recordPlaybackTelemetrySnapshot()
    }

    return audio
    .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { _ in
      updateWatchRewards()
      // Read the current item/status rather than a queued notification's value,
      // which can belong to an item that was replaced in the meantime.
      guard model.revealPlaybackIfStarted() else { return }
      recordPlaybackEvent(
        "playback_presented",
        flags: ["startup_complete": model.startupProgress.hasStarted]
      )
    }
    .onReceive(
      NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
    ) { _ in
      model.beginPlaybackAbsence(.background, isVOD: isVOD)
      backgroundedAt = Date()
      suspendNativePlayback()
      updateWatchRewards()
      recordPlaybackEvent("app_backgrounded")
      recordPlaybackTelemetrySnapshot()
      resetPlaybackHealth()
      Task { await model.playbackTelemetry.flush() }
    }
    .onReceive(
      // Don't overtake suspension interruptions queued on the same run loop.
      NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
        .receive(on: RunLoop.main)
    ) { _ in
      guard UIApplication.shared.applicationState != .background else { return }
      recordPlaybackEvent(
        "app_foregrounded",
        metrics: [
          "background_duration_seconds":
            backgroundedAt.map { Date().timeIntervalSince($0) } ?? 0
        ]
      )
      handleReturnToForeground()
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemNewAccessLogEntry)) {
      notification in
      guard let item = notification.object as? AVPlayerItem, item == player.currentItem else {
        return
      }
      recordCurrentAccessLog()
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemNewErrorLogEntry)) {
      notification in
      guard let item = notification.object as? AVPlayerItem, item == player.currentItem else {
        return
      }
      recordCurrentErrorLog()
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemTimeJumped)) {
      notification in
      guard let item = notification.object as? AVPlayerItem, item == player.currentItem else {
        return
      }
      recordPlaybackEvent(
        "avplayer_time_jumped",
        metrics: ["playhead_seconds": max(CMTimeGetSeconds(item.currentTime()), 0)],
        flags: [
          "user_paused": isUserPaused,
          "scrubbing": isScrubbing,
          "pinned_to_live": pinnedToLive,
        ]
      )
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemPlaybackStalled)) {
      notification in
      guard let stalledItem = notification.object as? AVPlayerItem else { return }
      guard stalledItem == player.currentItem else { return }
      // Ignore stalls while intentionally paused or scrubbing for DVR rewind.
      guard !isUserPaused, !isScrubbing, !isSleeping, backgroundedAt == nil,
        channelPageTarget == nil else { return }
      recordPlaybackEvent(
        "avplayer_stall_notification",
        level: .warning,
        metrics: ["buffer_ahead_seconds": bufferAheadSeconds(stalledItem) ?? -1],
        flags: [
          "buffer_empty": stalledItem.isPlaybackBufferEmpty,
          "likely_to_keep_up": stalledItem.isPlaybackLikelyToKeepUp,
        ]
      )
      let now = Date()
      guard now.timeIntervalSince(lastStallNotificationAt) >= stallNotificationDebounceSeconds
      else { return }
      lastStallNotificationAt = now
      recordAudioPlaybackState(reason: "playback_stalled")
      if isUsingAltSource {
        model.altRecovery.notePlaybackStall(now: ProcessInfo.processInfo.systemUptime)
      }
      if model.startupProgress.hasStarted {
        markDiagnosticsStall(reason: "AVPlayerItemPlaybackStalled")
      }
      // A stall notification is not proof of a deadlock. The watchdog handles
      // sustained stalls; forcing play here can consume the remaining buffer.
      recordPlaybackEvent(
        "native_buffer_wait_preserved",
        attributes: ["reason": "stall_notification"],
        metrics: ["buffer_ahead_seconds": bufferAheadSeconds(stalledItem) ?? -1],
        flags: ["startup_complete": model.startupProgress.hasStarted]
      )
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) {
      notification in
      guard let item = notification.object as? AVPlayerItem, item == player.currentItem else {
        return
      }
      let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
      recordPlaybackEvent(
        "failed_to_play_to_end",
        level: .error,
        attributes: PlaybackTelemetryRecorder.errorAttributes(error)
      )
      recordCurrentErrorLog()
      if model.isUsingNativeHLS {
        recoverNativeHLS(.unavailable)
      }
      if isUsingAltSource, let master = altYouTubeMasterURL, currentSourceURL == master {
        model.altRecovery.noteTerminalFailure()
        recoverAltSourceIfNeeded(reason: "failed_to_play_to_end")
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) {
      notification in
      guard let endedItem = notification.object as? AVPlayerItem else { return }
      guard endedItem == player.currentItem else { return }
      recordPlaybackEvent("avplayer_reached_end", flags: ["viewer_paused": isUserPaused])
      recordPlaybackTelemetrySnapshot()
      // Ignore while intentionally paused or scrubbing for DVR rewind.
      guard !isUserPaused, !isScrubbing else { return }
      // A live HLS that ends with #EXT-X-ENDLIST plays to the very end and then
      // pauses here on a frozen final frame. Confirm with Twitch and surface the
      // offline empty state instead of leaving the viewer on a dead frame.
      if !presentConfirmedBroadcastEndIfNeeded(reachedEnd: true) {
        probeOfflineIfStreamEnded()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification)) {
      notification in
      guard let changedPlayer = notification.object as? AVPlayer, changedPlayer === player else { return }
      recordPlaybackEvent("avplayer_rate_changed",
        attributes: ["reason": notification.userInfo?[AVPlayer.rateDidChangeReasonKey] as? String ?? "unknown"],
        metrics: ["rate": Double(player.rate)],
        flags: ["viewer_paused": isUserPaused,
          "automatically_waits": player.automaticallyWaitsToMinimizeStalling])
    }
    .onDisappear {
      model.routeResumeTask?.cancel()
      model.qualitySwitchTask?.cancel()
      model.audioTakeoverTask?.cancel()
      model.audioTakeoverTask = nil
      cancelNativeStartup()
      model.channelMetadataTask?.cancel()
      model.channelMetadataTask = nil
      model.mediaServicesResetPending = false
      model.mediaServicesUnavailable = false
      model.audioInterrupted = false
      model.watchTracker.stop()
      model.nativeRefreshTask?.cancel()
      model.nativeNeedsRefresh = false
      model.livePlaybackReturn = LivePlaybackReturnState()
      backgroundedAt = nil
      hideTask?.cancel()
      focusRecoveryTask?.cancel()
      multiviewFocusTask?.cancel()
      chatSyncSendClearTask?.cancel()
      outgoingRaidFollowTask?.cancel()
      model.resetChatReading()
      trackpad.stop()
      sleepTimerTask?.cancel()
      resetAltSourceWork()
      stopPlaybackWatchdog()
      stopLatencyMonitor()
      stopScrubInput()
      audioLevelMonitor.stop()
      removeVODTimeObserver()
      replay.stop()
      stopPlaybackTelemetry(reason: "player_disappeared")
      player.pause()
      replacePlaybackItem(with: nil)
      captionController.stop()
      model.creatorSession.stop()
      model.eventSubChannel = nil
      eventSub.stop()
      // Hand go-live suppression back to Home now that no channel is on screen.
      if !isMultiviewCompact { goLive?.suppressedLogin = nil }
      setIdleTimer(disabled: false)
    }
  }

  /// Siri Remote input: the Back (menu) button and directional moves that
  /// reveal controls or drive chat scrolling.
  func remoteCommandHandlers(_ content: some View) -> some View {
    singlePlayerMoveHandler(singlePlayerExitHandler(content))
    .onChange(of: model.multiviewContext?.exitRequests) { old, new in
      guard let old, let new else { return }
      for _ in 0..<max(0, min(2, new &- old)) { handlePlayerExitCommand() }
    }
    .onChange(of: model.multiviewContext?.moveRequests) { _, _ in
      guard let direction = model.multiviewContext?.moveDirection else { return }
      handlePlayerMoveCommand(direction)
    }
    .onChange(of: model.multiviewContext?.watchRequests) { _, _ in
      guard let channel = model.multiviewContext?.requestedChannel else { return }
      switch channel.platform {
      case .twitch: followRaid(channel.login)
      case .kick:
        if currentLiveTarget == PlatformLiveTarget(platform: .kick, channel: channel.login) {
          model.multiviewContext?.reloadID = UUID()
        } else {
          switchToKickSource(channel: channel.login)
        }
      case .youtube:
        Task { await switchToAltYouTubeSource(resolvedTarget: channel.login) }
      }
    }
  }

  func handlePlayerMoveCommand(_ direction: MoveCommandDirection) {
    guard !isMultiviewCompact, !showRewards, !isQualityMenuPresented, errorMessage == nil else { return }
    // While actively scrolling with the chrome hidden, route every directional
    // input through the scroll handler (and swallow horizontal) so a stray
    // swipe can't surface the chrome and bump you out of the scroll.
    if !showControls, showChat, isChatScrolling {
      switch direction {
      case .up: handleChatUpPress()
      case .down: handleChatDownPress()
      default: break
      }
      return
    }
    if !showControls {
      // From the bare video a directional press reveals the familiar controls.
      guard !isOffline else {
        scheduleHide()
        return
      }
      switch direction {
      case .up:
        pendingControlFocus = .quality
        revealControls(preferredFocus: .quality)
      case .left:
        pendingControlFocus = .streamInfo
        revealControls(preferredFocus: .streamInfo)
      case .right:
        if !showChat {
          toggleChatVisibility()
        }
        pendingControlFocus = .chatToggle
        revealControls(preferredFocus: chatFocusAnchor)
      case .down where showChat && (isChatScrolling || chatSoftPauseRemaining != nil):
        handleChatDownPress()
      default:
        pendingControlFocus = .quality
        revealControls(preferredFocus: .quality)
      }
    } else {
      scheduleHide()
    }
  }

  @ViewBuilder
  private func singlePlayerMoveHandler(_ content: some View) -> some View {
    if model.multiviewContext == nil {
      content.onMoveCommand { handlePlayerMoveCommand($0) }
    } else {
      content
    }
  }

  @ViewBuilder
  private func singlePlayerExitHandler(_ content: some View) -> some View {
    if model.multiviewContext == nil {
      content.onExitCommand { handlePlayerExitCommand() }
    } else {
      // Membership never changes during zoom. Unlike a nil handler, omitting
      // this modifier leaves the wall's single remote-command owner intact.
      content
    }
  }

  func handlePlayerExitCommand() {
    guard !isMultiviewCompact else { return }
    if model.multiviewContext != nil {
      recordPlaybackEvent("multiview_exit_handled", flags: [
        "controls_visible": showControls, "quality_menu_presented": isQualityMenuPresented
      ])
    }
    if showRewards {
      closeRewards()
    } else if isSleeping {
      wakeFromSleep()
    } else if isChatScrolling || chatSoftPauseRemaining != nil {
      resumeChatLive(restoreFocus: true)
    } else if showChatSettings {
      if chatSettingsPage != .main {
        closeSubpage()
      } else {
        showChatSettings = false
        focus = .chatSettingsButton
      }
    } else if showControls {
      hideControls()
    } else {
      closePlayer()
    }
  }

  /// The focus state machine that keeps tvOS focus on valid targets across
  /// controls, chat, the chat-settings panel, and the rewind scrubber.
  func focusManagementHandler(_ content: some View) -> some View {
    content
    .onChange(of: scrubberOwnsInput) { _, ownsInput in
      // Chat and overlays can take input before a focus correction is delivered.
      if ownsInput { startScrubInput() }
      else { stopScrubInput() }
    }
    .onChange(of: focus) { oldFocus, newFocus in
      guard !isMultiviewCompact, !showRewards, errorMessage == nil else { return }
      // Reject stray targets before running their focus side effects, especially
      // VOD's resume-on-departure handling. Banners deliberately release chat.
      if isChatScrolling, let newFocus, newFocus != chatFocusAnchor, newFocus != .video {
        if isBannerFocus(newFocus) {
          resumeChatLive()
        } else {
          focus = chatFocusAnchor
          return
        }
      }
      // Disarm the chat-input hop the moment focus is back on a control button, so
      // the composer drops out of the engine again and a plain swipe can't reach it.
      if isControlRowButton(newFocus), chatInputArmed {
        chatInputArmed = false
      }
      // The seek bar is only focusable while requested/held; once focus leaves it
      // (e.g. a down-press back to a control) drop it out of the engine again so
      // it can't be a vertical magnet on the next swipe.
      if oldFocus == .rewindScrubber, newFocus != .rewindScrubber, seekBarRequested {
        seekBarRequested = false
      }
      // Track when the composer becomes focused so an up-swipe that rides in on
      // a diagonal move from the chat-toggle button can't accidentally pause.
      if newFocus == .chatInput, oldFocus != .chatInput {
        chatInputFocusedAt = Date()
      }
      // VOD: moving focus into the chat scroller (right off the collapse button)
      // immediately surfaces the paused indicator, and leaving it resumes the
      // replay's auto-scroll — so chat pause/scroll is driven purely by focus.
      if isVOD {
        if newFocus == .chatScroller, oldFocus != .chatScroller {
          chatInputFocusedAt = Date()
          if !isChatScrolling, chatSoftPauseRemaining == nil { startSoftPause() }
        } else if oldFocus == .chatScroller, newFocus != .chatScroller {
          if isChatScrolling || chatSoftPauseRemaining != nil { resumeChatLive() }
        }
      }
      if !isChatScrolling, chatSoftPauseRemaining != nil {
        // Lightweight read pause: navigating away to a real control (or a bottom
        // banner claiming focus) resumes live so the frozen state can't get stranded.
        if let newFocus, newFocus != chatFocusAnchor,
          isControlFocus(newFocus) || isBannerFocus(newFocus) {
          resumeChatLive()
        }
      }

      if showChatSettings {
        guard let newFocus else {
          focus = chatFocusPin ?? lastChatSettingsFocus
          return
        }

        // A bottom banner (go-live / outgoing raid) may surface over the open
        // settings panel and claim focus. Let it through rather than bouncing it
        // back to the panel's last control.
        if isBannerFocus(newFocus) { return }

        // A control was just activated: defend it against the transient focus
        // jump tvOS performs when toggling an option resizes the panel, which
        // dumps focus onto the section's first focusable (the back button). We
        // only revert that specific spurious target so deliberate navigation to
        // any other control is never fought, and consume the pin after one move.
        if let pin = chatFocusPin, newFocus != pin {
          chatFocusPin = nil
          chatFocusPinTask?.cancel()
          if newFocus == firstChatSettingsFocus {
            focus = pin
            return
          }
        }

        if isChatSettingsFocus(newFocus) {
          lastChatSettingsFocus = newFocus
        } else {
          // Focus landed on something the chat-settings registry doesn't know,
          // so bounce back to the last good control. If you just added a control
          // to the settings panel and it won't hold focus, the cause is almost
          // certainly a missing case in `isChatSettingsFocus(_:)` — this is the
          // recurring trap. Surface it loudly in debug builds.
          #if DEBUG
          if showChatSettings, newFocus != .video {
            print(
              "⚠️ [chat-settings focus] '\(newFocus)' is not registered in "
                + "isChatSettingsFocus(_:), so focus is bouncing off it. Add this "
                + "case to that switch in PlayerView+BottomOverlay.swift."
            )
          }
          #endif
          focus = lastChatSettingsFocus
        }
        return
      }

      // Keep control navigation deterministic: if tvOS drops focus to nil
      // while controls are visible, immediately restore last valid control.
      guard showControls else {
        return
      }

      if let newFocus, isControlFocus(newFocus) {
        focusRecoveryTask?.cancel()
        lastControlFocus = newFocus
        scheduleHide()
      } else if newFocus == nil, !isQualityMenuPresented {
        // tvOS can briefly drop focus to nil after system surfaces (like Menu)
        // dismiss. Re-assert the last control if focus doesn't come back.
        focusRecoveryTask?.cancel()
        let target = lastControlFocus
        focusRecoveryTask = Task {
          try? await Task.sleep(for: .milliseconds(140))
          guard !Task.isCancelled else { return }
          await MainActor.run {
            guard showControls, !showChatSettings, !showRewards, !isQualityMenuPresented else { return }
            guard focus == nil else { return }
            focus = target
          }
        }
      }
    }
  }

  /// React to the experimental YouTube/Kick simulcast merge toggles by
  /// re-resolving the alternate source.
  func simulcastToggleHandlers(_ content: some View) -> some View {
    content
    .onChange(of: experimentalYouTubeMergeEnabled) { _, _ in
      applyExperimentalYouTubeSettings()
    }
    .onChange(of: experimentalKickMergeEnabled) { _, _ in
      applyExperimentalKickSettings()
    }
  }

  /// Reset per-channel state when the active channel changes and refresh the
  /// YouTube/Kick auto-resolved simulcast targets for the new channel.
  func channelChangeHandlers(_ content: some View) -> some View {
    content
    .onChange(of: activeChannel) { _, _ in
      if model.didInitializeLiveSource, let root = model.creatorSession.sources?.root,
        root.channel != activeChannel {
        model.livePlatform = .twitch
        model.twitchPlaybackTarget = activeChannel
        model.creatorSession.start(.init(platform: .twitch, channel: activeChannel))
      }
      showRewards = false
      model.watchTracker.stop()
      // A manual override is scoped to the channel it was entered for; clear it
      // when the channel changes (e.g. following a raid) so it can't leak.
      experimentalYouTubeMergeChannelOrURL = ""
      youtubeAutoResolvedTarget = ""
      // The alternate (YouTube) source is per-channel; drop it on a channel
      // change so a stale simulcast URL can't leak into the next stream.
      model.didFallbackFromYouTube = false
      isUsingAltSource = false
      altYouTubeMasterURL = nil
      altSourceStatus = nil
      youtubeSourceAvailable = false
      youtubeViewerCount = nil
      // Auto-default vs. manual intent is per-channel: clear the manual flag so
      // the "prefer YouTube" auto-default can apply once on the new channel.
      didManuallySelectSource = false
      experimentalKickMergeChannelOrURL = ""
      kickAutoResolvedTarget = ""
      // The rewind window is per-stream: drop the previous channel's DVR history.
      lowLatencyProxy.resetDVR()
      // …and any resolved/active hand-off into the previous channel's VOD.
      resetVODHandoff()
      isUserPaused = false
      // Keep the go-live watcher from toasting whatever we just switched to.
      goLive?.suppressedLogin = activeChannel
    }
    .task(id: activeChannel) {
      guard !isMultiviewCompact, initialPlatform == .twitch else { return }
      await refreshYouTubeAutoTarget()
    }
    .task(id: isLoading) {
      // After a slow preferred-source lookup falls back, still allow a manual
      // YouTube choice without replacing the Twitch stream that already started.
      guard !isMultiviewCompact, !isLoading, !isUsingAltSource, !youtubeSourceAvailable else { return }
      await refreshYouTubeSourceAvailability()
    }
    .task(id: activeChannel) {
      guard !isMultiviewCompact, initialPlatform == .twitch else { return }
      await refreshKickAutoTarget()
    }
  }

  /// Rebuild the live playback pipeline when the low-latency proxy or stream
  /// rewind toggles change.
  func playbackPipelineHandlers(_ content: some View) -> some View {
    content
    .onChange(of: lowLatencyProxyEnabled) { _, _ in
      guard !isVOD else { return }
      if suppressLowLatencyToggleReload {
        suppressLowLatencyToggleReload = false
        return
      }
      // Rebuild the asset pipeline so the proxy is attached/detached cleanly.
      configurePlayerForLive()
      Task { await load(reason: "lowLatencyToggle") }
    }
    .onChange(of: streamRewindEnabled) { _, _ in
      guard !isVOD else { return }
      // Toggling Stream Rewind changes whether the proxy retains history (and,
      // when low-latency is off, whether the proxy is attached at all), so
      // rebuild the pipeline from a clean DVR state.
      lowLatencyProxy.resetDVR()
      configurePlayerForLive()
      Task { await load(reason: "rewindToggle") }
    }
  }

  /// Keep the on-device caption engine in sync with playback state and the
  /// active (Twitch vs YouTube) audio source.
  func captionSyncHandlers(_ content: some View) -> some View {
    content
    .onChange(of: captionsEnabled) { _, _ in syncCaptions() }
    .onChange(of: captionsTimingOffset) { _, _ in syncCaptions() }
    .onChange(of: captionAudioSourceURL) { _, _ in syncCaptions() }
    // Switching between the Twitch and YouTube simulcast sources changes which
    // stream's audio the captions must transcribe; re-sync so captions follow
    // the active source (and recover when switching back to Twitch).
    .onChange(of: isUsingAltSource) { _, _ in syncCaptions() }
    .onChange(of: isLoading) { _, _ in syncCaptions() }
    .onChange(of: isOffline) { _, _ in syncCaptions() }
  }
}
