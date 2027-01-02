import AVFoundation
import Foundation

struct NativeStartupBuffer {
  private var drained: (clock: Double, edge: Double, uptime: Double)?
  private var progress = LivePlaybackStartup.Progress()

  mutating func ready(clock: Double, buffer: Double?, playing: Bool, uptime: Double) -> Bool {
    // A short first range can drain before the next part arrives. Prefer a
    // second of headroom, but allow advancing streams with sparse range reports.
    let advancing = progress.observe(clock: clock, isPlaying: playing, now: uptime)
    return playing && ((buffer ?? 0) >= 1 || (advancing && (buffer ?? 1) >= 0.25))
  }

  mutating func needsRealignment(clock: Double, edge: Double?, buffer: Double?,
                                 waiting: Bool, uptime: Double) -> Bool {
    guard waiting, let edge, clock.isFinite, edge.isFinite, let buffer,
      buffer >= 0, buffer < 0.25 else {
      drained = nil
      return false
    }
    guard let drained, abs(clock - drained.clock) < 0.05, edge >= drained.edge else {
      self.drained = (clock, edge, uptime)
      return false
    }
    return uptime - drained.uptime >= 1.5 && edge - drained.edge >= 1.5
  }
}

extension PlayerModel {
  func cancelNativeStartup() {
    nativeStartupTask?.cancel()
    nativeStartupTask = nil
    nativeStartupItem?.cancelPendingSeeks()
    nativeStartupItem = nil
  }
}

extension PlayerView {
  func cancelNativeStartup() { model.cancelNativeStartup() }

  /// Position the new native item before showing video. Only a drained,
  /// stationary startup can re-align; ordinary drift still uses held rate.
  func startNativePlaybackAtLiveEdge() {
    guard model.nativeStartupTask == nil, let item = player.currentItem,
      model.isUsingNativeHLS, !model.nativeStartupComplete, shouldPlayAltSource else { return }
    let generation = model.nativeGeneration
    let intent = model.nativePositionIntent
    model.nativeStartupItem = item
    isLoading = true
    // AVPlayer does not publish a live seekable range until preparation starts.
    // The loading surface remains up until the owned alignment below completes.
    player.play()
    model.nativeStartupTask = Task { @MainActor in
      defer {
        if !Task.isCancelled, model.nativeStartupItem === item {
          model.nativeStartupItem = nil
          model.nativeStartupTask = nil
        }
      }
      let deadline = ContinuousClock.now.advanced(by: .seconds(startupPlaybackTimeoutSeconds))
      // Align as soon as AVPlayer can seek. Sustained clock progress gates
      // rate adjustments, not the first live position or presentation.
      while item.status != .readyToPlay || item.seekableTimeRanges.isEmpty {
        guard nativeStartupIsCurrent(item, generation: generation, intent: intent) else { return }
        if item.status == .failed {
          recoverNativeHLS(.unavailable)
          return
        }
        if ContinuousClock.now >= deadline {
          recoverNativeHLS(.timeout)
          return
        }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
      }
      guard nativeStartupIsCurrent(item, generation: generation, intent: intent) else { return }
      let target = await model.nativeHLS?.origin.liveTargetDate()
      let sourceBuffer = await model.nativeHLS?.origin.snapshot().forwardBuffer
      guard nativeStartupIsCurrent(item, generation: generation, intent: intent) else { return }
      if let sourceBuffer {
        item.preferredForwardBufferDuration = max(activeLivePlaybackPolicy.preferredForwardBufferDuration, sourceBuffer)
      }
      item.automaticallyPreservesTimeOffsetFromLive = false
      if player.timeControlStatus == .playing, let target, let displayed = item.currentDate(),
        target.timeIntervalSince(displayed) <= NativeLiveCatchUp.startupToleranceSeconds {
        recordPlaybackEvent("native_startup_already_live")
      } else {
        let offset = item.recommendedTimeOffsetFromLive
        if offset.seconds.isFinite, offset.seconds >= 0 { item.configuredTimeOffsetFromLive = offset }
        recordPlaybackEvent("native_startup_alignment_started")
        guard await alignNativeStartup(item, generation: generation, intent: intent) else { return }
        recordPlaybackEvent("native_startup_alignment_completed")
      }
      var startup = NativeStartupBuffer()
      var realigned = false
      let started = ProcessInfo.processInfo.systemUptime
      while nativeStartupIsCurrent(item, generation: generation, intent: intent) {
        let now = ProcessInfo.processInfo.systemUptime
        let buffer = bufferAheadSeconds(item)
        let playing = player.timeControlStatus == .playing
        let clock = item.currentTime().seconds
        if !model.nativeStartupComplete,
          player.isExternalPlaybackActive || startup.ready(clock: clock, buffer: buffer, playing: playing, uptime: now) {
          model.nativeStartupComplete = true
          if model.revealPlaybackIfStarted() {
            recordPlaybackEvent("playback_presented", metrics: ["buffer_ahead_seconds": buffer ?? -1],
              flags: ["startup_complete": model.startupProgress.hasStarted])
          }
          if applyStartupRewindIfNeeded() { return }
        }
        if item.status == .failed || ContinuousClock.now >= deadline {
          if !model.nativeStartupComplete { recoverNativeHLS(.timeout) }
          return
        }
        if model.nativeStartupComplete, realigned || now - started >= 6 { return }
        if player.isExternalPlaybackActive || model.playbackTelemetry.isSeekPending { return }
        if !realigned, now - started < 6,
          startup.needsRealignment(clock: clock, edge: liveSeekableEdgeSeconds(item),
            buffer: buffer, waiting: player.timeControlStatus == .waitingToPlayAtSpecifiedRate, uptime: now) {
          realigned = true
          startup = NativeStartupBuffer()
          cancelNativeCatchUp(reason: "startup_buffer_realign")
          recordPlaybackEvent("native_startup_buffer_realign", level: .warning,
            metrics: ["buffer_ahead_seconds": buffer ?? -1])
          guard await alignNativeStartup(item, generation: generation, intent: intent) else { return }
          continue
        }
        do { try await Task.sleep(for: .milliseconds(model.nativeStartupComplete ? 200 : 50)) }
        catch { return }
      }
    }
  }

  private func alignNativeStartup(_ item: AVPlayerItem, generation: UUID, intent: UUID) async -> Bool {
    let timeout = Task { @MainActor in
      do { try await Task.sleep(for: .seconds(5)) } catch { return }
      guard model.nativeStartupItem === item else { return }
      item.cancelPendingSeeks()
    }
    let positioned = await item.seek(to: CMTime.positiveInfinity,
                                    toleranceBefore: .zero, toleranceAfter: .zero)
    timeout.cancel()
    guard nativeStartupIsCurrent(item, generation: generation, intent: intent) else { return false }
    guard positioned else {
      recoverNativeHLS(.timeout)
      return false
    }
    if player.timeControlStatus != .playing { player.play() }
    return true
  }

  func nativeStartupIsCurrent(_ item: AVPlayerItem, generation: UUID, intent: UUID) -> Bool {
    !Task.isCancelled && model.nativeStartupItem === item && player.currentItem === item
      && generation == model.nativeGeneration && intent == model.nativePositionIntent
      && model.isUsingNativeHLS && !model.nativeNeedsRefresh && !isVOD && !isUsingAltSource
      && !isOffline && pinnedToLive && shouldPlayAltSource
  }
}
