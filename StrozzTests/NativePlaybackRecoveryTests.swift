import AVFoundation
import XCTest
@testable import Strozz

final class NativePlaybackRecoveryTests: XCTestCase {
  func testDiagnosticRetryWindowExpiresWithoutSpendingAnotherAttempt() {
    var policy = NativePlaybackRecovery()
    let start = Date(timeIntervalSince1970: 100)
    XCTAssertTrue(policy.takeRetry(for: .timeout, at: start))
    XCTAssertTrue(policy.takeRetry(for: .unavailable, at: start.addingTimeInterval(5)))
    XCTAssertEqual(policy.attemptsInWindow(at: start.addingTimeInterval(10)), 2)
    XCTAssertEqual(policy.retryDelay(at: start.addingTimeInterval(10)), 50)
    XCTAssertEqual(policy.attemptsInWindow(at: start.addingTimeInterval(61)), 1)
    XCTAssertEqual(policy.retryDelay(at: start.addingTimeInterval(61)), 0)
    XCTAssertEqual(policy.attempts.count, 2, "Reading diagnostics cannot consume or reset recovery policy")
  }

  func testTransientFailuresRetryWithinOneSharedRollingBudget() {
    var policy = NativePlaybackRecovery()
    let start = Date(timeIntervalSince1970: 100)
    XCTAssertTrue(policy.takeRetry(for: .unavailable, at: start))
    XCTAssertTrue(policy.takeRetry(for: .timeout, at: start.addingTimeInterval(5)))
    XCTAssertFalse(policy.takeRetry(for: .transition, at: start.addingTimeInterval(10)))
    XCTAssertTrue(policy.takeRetry(for: .unavailable, at: start.addingTimeInterval(61)))
    XCTAssertFalse(policy.takeRetry(for: .invalidMedia, at: start.addingTimeInterval(62)))
  }

  func testUnsupportedFormatsDoNotWasteRetryBudget() {
    var policy = NativePlaybackRecovery()
    for error in [NativeHLSError.unsupported, .transportCodec, .transportTable, .partDuration] {
      XCTAssertFalse(policy.takeRetry(for: error))
      XCTAssertTrue(policy.attempts.isEmpty)
    }
  }

  func testInterruptedTimelineAndIndexerFailuresCanUseFreshNativeEngine() {
    for error in [NativeHLSError.transition, .invalidMedia, .indexerOverrun, .transportKeyframe] {
      var policy = NativePlaybackRecovery()
      XCTAssertTrue(policy.takeRetry(for: error))
    }
  }

  func testTransientResolutionFailuresShareTheNativeRetryBudget() {
    let now = Date(timeIntervalSince1970: 100)
    var policy = NativePlaybackRecovery()
    XCTAssertTrue(policy.takeRetry(for: .unavailable, at: now))
    XCTAssertTrue(policy.takeResolutionRetry(
      for: NSError(domain: NSURLErrorDomain, code: URLError.networkConnectionLost.rawValue), at: now))
    XCTAssertFalse(policy.takeResolutionRetry(for: URLError(.timedOut), at: now))
    XCTAssertTrue(policy.takeResolutionRetry(for: URLError(.timedOut), at: now.addingTimeInterval(61)))
  }

  func testOnlyTransientTransportErrorsCanRetryResolution() {
    for code in [URLError.networkConnectionLost, .timedOut, .cannotConnectToHost,
                 .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet] {
      var policy = NativePlaybackRecovery()
      XCTAssertTrue(policy.takeResolutionRetry(for: URLError(code)))
    }
    let permanent: [Error] = [PlaybackError.http(401), PlaybackError.http(403), PlaybackError.offline,
      URLError(.serverCertificateUntrusted), URLError(.cancelled), NativeHLSError.partDuration]
    for error in permanent {
      var policy = NativePlaybackRecovery()
      XCTAssertFalse(policy.takeResolutionRetry(for: error))
      XCTAssertTrue(policy.attempts.isEmpty)
    }
  }
}

@MainActor
final class NativeRecoveryIntegrationTests: XCTestCase {
  private func withModel(
    loadStreamStatus: @escaping @Sendable (String) async -> StreamLiveStatus = { _ in .unknown },
    resolveLivePlayback: (@Sendable (PlatformLiveTarget) async throws -> StreamPlayback)? = nil,
    creatorSession: CreatorLiveSession? = nil,
    _ body: (PlayerModel, PlayerView) async throws -> Void
  ) async rethrows {
    let defaults = UserDefaults.standard
    let keys = [PersistenceKey.preferredQuality, PersistenceKey.livePlaybackProfile]
    let saved = keys.map { defaults.object(forKey: $0) }
    defaults.set("Auto", forKey: PersistenceKey.preferredQuality)
    defaults.set(LivePlaybackProfile.nativeLowLatency.rawValue, forKey: PersistenceKey.livePlaybackProfile)
    let model = PlayerModel(loadStreamStatus: loadStreamStatus,
      resolveLivePlayback: resolveLivePlayback ?? { try await $0.resolvePlayback() },
      creatorSession: creatorSession)
    model.activeChannel = "fixture"
    model.isUsingNativeHLS = true
    model.isUserPaused = true
    model.player.isMuted = true
    model.currentSourceURL = URL(string: "https://example.invalid/old-master.m3u8")!
    model.nativeHLS = NativeLowLatencyHLS(sourceURL: model.currentSourceURL!, headers: [:], history: 30) { _ in }
    let view = PlayerView(channel: "fixture", auth: TwitchAuthSession(), model: model)
    defer {
      model.nativeRefreshTask?.cancel()
      model.nativeHLS?.stop()
      model.player.pause()
      model.player.replaceCurrentItem(with: nil)
      view.stopLatencyMonitor()
      view.stopPlaybackWatchdog()
      for (key, value) in zip(keys, saved) {
        if let value { defaults.set(value, forKey: key) }
        else { defaults.removeObject(forKey: key) }
      }
    }
    try await body(model, view)
  }

  private func broadcastSession() -> CreatorLiveSession {
    let session = CreatorLiveSession(resolve: { CreatorLiveSources(root: $0) },
      loadTwitch: { _ in .unknown }, defaults: nil)
    session.start(.init(platform: .twitch, channel: "fixture"))
    session.hermes.prepareBroadcastFixture(channel: "fixture")
    return session
  }

  func testStreamDownReplacesTerminalErrorWithoutWaitingForAnotherProbe() async {
    let session = broadcastSession()
    defer { session.stop() }
    await withModel(creatorSession: session) { model, view in
      model.isUserPaused = false
      view.failNativeHLS(.unavailable)
      await model.offlineProbeTask?.value
      XCTAssertNotNil(model.errorMessage)
      session.hermes.handle(HermesBroadcastTests.frame("stream-down"))
      view.handleBroadcastStatus(session.twitchBroadcastStatus)
      XCTAssertTrue(model.isOffline)
      XCTAssertNil(model.errorMessage)
      XCTAssertNil(model.nativeHLS)
      XCTAssertNil(model.nativeFallbackReason)
      XCTAssertNil(model.nativeRefreshTask)
    }
  }

  func testStreamDownPreservesPausedItemAndDoesNotStopLinkedKickVideo() async {
    let session = broadcastSession()
    defer { session.stop() }
    await withModel(creatorSession: session) { model, view in
      let item = AVPlayerItem(asset: AVMutableComposition())
      model.player.replaceCurrentItem(with: item)
      session.hermes.handle(HermesBroadcastTests.frame("stream-down"))
      view.handleBroadcastStatus(session.twitchBroadcastStatus)
      XCTAssertFalse(model.isOffline)
      XCTAssertTrue(model.player.currentItem === item)
      model.isUserPaused = false
      model.livePlatform = .kick
      model.kickPlaybackTarget = "fixture-kick"
      view.handleBroadcastStatus(session.twitchBroadcastStatus)
      XCTAssertFalse(model.isOffline)
      XCTAssertTrue(model.player.currentItem === item)
      model.livePlatform = .twitch
      XCTAssertTrue(view.presentConfirmedBroadcastEndIfNeeded(reachedEnd: true))
      XCTAssertTrue(model.isOffline)
    }
  }

  func testConnectionLossDoesNotTurnNativeFailureIntoOffline() async {
    let session = broadcastSession()
    defer { session.stop() }
    await withModel(creatorSession: session) { model, view in
      model.isUserPaused = false
      view.failNativeHLS(.unavailable)
      await model.offlineProbeTask?.value
      session.hermes.invalidateBroadcastStatus()
      view.handleBroadcastStatus(session.twitchBroadcastStatus)
      XCTAssertFalse(model.isOffline)
      XCTAssertNotNil(model.errorMessage)
    }
  }

  func testRaidKeepsPrecedenceAndCancelRestoresConfirmedOfflineWithoutAnItem() async {
    let session = broadcastSession()
    defer { session.stop() }
    await withModel(creatorSession: session) { model, view in
      model.isUserPaused = false
      view.beginOutgoingRaidFollow(.init(toLogin: "target", toDisplayName: "Target",
        toBroadcasterID: "42", viewerCount: 1))
      session.hermes.handle(HermesBroadcastTests.frame("stream-down"))
      view.handleBroadcastStatus(session.twitchBroadcastStatus)
      XCTAssertFalse(model.isOffline)
      XCTAssertTrue(view.isFollowingOutgoingRaid)
      view.cancelOutgoingRaid()
      XCTAssertTrue(model.isOffline)
      XCTAssertFalse(view.isFollowingOutgoingRaid)
    }
  }

  func testBroadcastEndInvalidatesPendingNativeRefresh() async {
    let session = broadcastSession()
    defer { session.stop() }
    await withModel(creatorSession: session) { model, view in
      model.isUserPaused = false
      var reply: CheckedContinuation<StreamPlayback, Never>?
      view.suspendNativePlayback()
      view.refreshNativeAfterSuspension {
        await withCheckedContinuation { reply = $0 }
      }
      let refresh = model.nativeRefreshTask
      for _ in 0..<100 {
        if reply != nil { break }
        await Task.yield()
      }
      XCTAssertNotNil(reply)
      session.hermes.handle(HermesBroadcastTests.frame("stream-down"))
      view.handleBroadcastStatus(session.twitchBroadcastStatus)
      XCTAssertTrue(model.isOffline)
      reply?.resume(returning: .init(master: URL(string: "https://example.invalid/stale.m3u8")!, qualities: []))
      await refresh?.value
      XCTAssertNil(model.player.currentItem)
      XCTAssertTrue(model.isOffline)
    }
  }

  func testTerminalNativeFailureConfirmsOfflineAfterRemovingThePlayerItem() async {
    await withModel(loadStreamStatus: { _ in .offline }) { model, view in
      model.isUserPaused = false
      view.failNativeHLS(.unavailable)
      let probe = model.offlineProbeTask
      XCTAssertNotNil(probe, "An ended stream must still be checked after its failed item is removed")
      await probe?.value
      XCTAssertTrue(model.isOffline)
      XCTAssertNil(model.errorMessage)
      XCTAssertNil(model.player.currentItem)
      XCTAssertFalse(model.mon.offlineProbeInFlight)
    }
  }

  func testFailedCompactPaneRechecksStaleLiveStatusWithoutManualRetry() async {
    let gate = OfflineStatusReplyGate()
    await withModel(loadStreamStatus: { _ in await gate.load() }) { model, view in
      model.multiviewContext = MultiviewPlaybackContext()
      model.isUserPaused = false
      view.failNativeHLS(.invalidMedia)
      for _ in 0..<100 {
        if await gate.isWaiting { break }
        try? await Task.sleep(for: .milliseconds(5))
      }
      guard await gate.isWaiting else { return XCTFail("Missing initial status check") }
      await gate.reply(.live)
      await model.offlineProbeTask?.value
      XCTAssertNotNil(model.errorMessage)
      let monitor = Task { await view.monitorFailedPane() }
      defer { monitor.cancel() }
      for _ in 0..<100 {
        if await gate.isWaiting { break }
        try? await Task.sleep(for: .milliseconds(100))
      }
      guard await gate.isWaiting else { return XCTFail("Missing automatic status recheck") }
      await gate.reply(.offline)
      await model.offlineProbeTask?.value
      XCTAssertTrue(model.isOffline)
      XCTAssertNil(model.errorMessage)
      XCTAssertNil(view.failedPaneTarget)
    }
  }

  func testTerminalNativeFailureDoesNotCallLiveOrUnknownStreamsOffline() async {
    for status in [StreamLiveStatus.live, .unknown] {
      await withModel(loadStreamStatus: { _ in status }) { model, view in
        model.isUserPaused = false
        view.failNativeHLS(.unavailable)
        XCTAssertNotNil(model.offlineProbeTask)
        await model.offlineProbeTask?.value
        XCTAssertFalse(model.isOffline)
        XCTAssertTrue(model.errorMessage?.contains("Native playback failed") == true)
        XCTAssertEqual(model.nativeFallbackReason, NativeHLSError.unavailable.rawValue)
      }
    }
  }

  func testOfflineReplyForRemovedFailedItemCannotReplaceNewPlayback() async throws {
    let gate = OfflineStatusReplyGate()
    await withModel(loadStreamStatus: { _ in await gate.load() }) { model, view in
      model.isUserPaused = false
      view.failNativeHLS(.unavailable)
      let probe = model.offlineProbeTask
      for _ in 0..<100 {
        if await gate.isWaiting { break }
        try? await Task.sleep(for: .milliseconds(5))
      }
      let waiting = await gate.isWaiting
      XCTAssertTrue(waiting)
      model.beginPlaybackLoad()
      let replacement = AVPlayerItem(url: URL(fileURLWithPath: "/nonexistent-offline-retry.m3u8"))
      view.replacePlaybackItem(with: replacement)
      model.isLoading = false
      await gate.reply(.offline)
      await probe?.value
      XCTAssertFalse(model.isOffline)
      XCTAssertNil(model.errorMessage)
      XCTAssertTrue(model.player.currentItem === replacement)
    }
  }

  func testOriginFailureResolvesFreshNativeSourceWithoutLegacyFallback() async throws {
    try await withModel { model, view in
      let old = model.nativeHLS
      let originalPlayer = model.player
      let fresh = URL(string: "https://example.invalid/new-master.m3u8")!
      view.recoverNativeHLS(.unavailable) { StreamPlayback(master: fresh, qualities: []) }
      await model.nativeRefreshTask?.value
      XCTAssertFalse(model.nativeHLS === old)
      XCTAssertEqual(model.nativeHLS?.sourceURL, fresh)
      XCTAssertTrue(model.isUsingNativeHLS)
      XCTAssertTrue(model.player === originalPlayer, "Only foreground return adds a non-failure player reset")
      XCTAssertNil(model.nativeFallbackReason)
      XCTAssertEqual(model.nativeRecovery.attempts.count, 1)
      XCTAssertEqual(view.selectedQualityOption, LivePlaybackProfile.nativeLowLatency.pickerLabel)
      XCTAssertEqual(model.player.rate, 0, "Retry must preserve a paused viewer")
      XCTAssertEqual((try XCTUnwrap(model.player.currentItem).asset as? AVURLAsset)?.url.scheme, NativeLowLatencyHLS.scheme)
    }
  }

  func testForegroundRefreshRecreatesPlayerAndPreservesPausedAudioPreferences() async throws {
    try await withModel { model, view in
      let oldPlayer = model.player
      let oldItem = AVPlayerItem(url: URL(fileURLWithPath: "/nonexistent-foreground.m3u8"))
      oldPlayer.replaceCurrentItem(with: oldItem)
      oldPlayer.volume = 0.35
      oldPlayer.isMuted = true
      oldPlayer.allowsExternalPlayback = false
      view.suspendNativePlayback()
      let fresh = URL(string: "https://example.invalid/resumed-master.m3u8")!
      view.refreshNativeAfterSuspension { StreamPlayback(master: fresh, qualities: []) }
      await model.nativeRefreshTask?.value
      XCTAssertFalse(model.player === oldPlayer)
      XCTAssertNil(oldPlayer.currentItem)
      XCTAssertEqual(oldPlayer.rate, 0)
      XCTAssertTrue(model.isUsingNativeHLS)
      XCTAssertEqual(model.nativeHLS?.sourceURL, fresh)
      XCTAssertEqual(model.player.volume, 0.35, accuracy: 0.001)
      XCTAssertTrue(model.player.isMuted)
      XCTAssertFalse(model.player.allowsExternalPlayback)
      XCTAssertTrue(model.isUserPaused)
      XCTAssertEqual(model.player.rate, 0)
      XCTAssertNotNil(model.player.currentItem)
      let resumedPlayer = model.player
      view.refreshNativeAfterSuspension {
        XCTFail("A completed foreground refresh must not run again")
        throw URLError(.cancelled)
      }
      XCTAssertTrue(model.player === resumedPlayer)
    }
  }

  func testCancelledForegroundResolveCannotReplaceAPlayerThatWasDismissed() async throws {
    try await withModel { model, view in
      let oldPlayer = model.player
      var continuation: CheckedContinuation<StreamPlayback, Never>?
      view.suspendNativePlayback()
      view.refreshNativeAfterSuspension {
        await withCheckedContinuation { continuation = $0 }
      }
      for _ in 0..<100 {
        if continuation != nil { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertNotNil(continuation)
      view.replacePlaybackItem(with: nil)
      continuation?.resume(returning: StreamPlayback(
        master: URL(string: "https://example.invalid/stale-resume.m3u8")!, qualities: []))
      await model.nativeRefreshTask?.value
      XCTAssertTrue(model.player === oldPlayer)
      XCTAssertNil(model.player.currentItem)
      XCTAssertNil(model.nativeHLS)
    }
  }

  func testForegroundRefreshRetriesLostConnectionAndPreservesPausedAudioPreferences() async {
    await withModel { model, view in
      let oldPlayer = model.player
      oldPlayer.volume = 0.35
      oldPlayer.isMuted = true
      var resolves = 0
      let fresh = URL(string: "https://example.invalid/reconnected-master.m3u8")!
      view.suspendNativePlayback()
      view.refreshNativeAfterSuspension {
        resolves += 1
        if resolves == 1 { throw URLError(.networkConnectionLost) }
        return StreamPlayback(master: fresh, qualities: [])
      }
      await model.nativeRefreshTask?.value
      XCTAssertEqual(resolves, 2)
      XCTAssertEqual(model.nativeRecovery.attempts.count, 1)
      XCTAssertNil(model.errorMessage)
      XCTAssertFalse(model.nativeNeedsRefresh)
      XCTAssertEqual(model.nativeHLS?.sourceURL, fresh)
      XCTAssertTrue(model.isUsingNativeHLS)
      XCTAssertFalse(model.player === oldPlayer)
      XCTAssertTrue(model.isUserPaused)
      XCTAssertEqual(model.player.rate, 0)
      XCTAssertTrue(model.player.isMuted)
      XCTAssertEqual(model.player.volume, 0.35, accuracy: 0.001)
    }
  }

  func testForegroundConnectionRetriesStopAtTheSharedNativeBudget() async {
    await withModel { model, view in
      var resolves = 0
      let oldPlayer = model.player
      view.suspendNativePlayback()
      view.refreshNativeAfterSuspension {
        resolves += 1
        throw URLError(.networkConnectionLost)
      }
      await model.nativeRefreshTask?.value
      XCTAssertEqual(resolves, 3)
      XCTAssertEqual(model.nativeRecovery.attempts.count, 2)
      XCTAssertNotNil(model.errorMessage)
      XCTAssertFalse(model.isLoading)
      XCTAssertTrue(model.nativeNeedsRefresh)
      XCTAssertTrue(model.player === oldPlayer)
      XCTAssertNil(model.nativeHLS)
      XCTAssertTrue(model.isUsingNativeHLS, "Never silently downgrade to the standard player")
    }
  }

  func testBackgroundingDuringConnectionRetryCannotRestartPlayback() async throws {
    try await withModel { model, view in
      var resolves = 0
      view.suspendNativePlayback()
      view.refreshNativeAfterSuspension {
        resolves += 1
        throw URLError(.networkConnectionLost)
      }
      let refresh = model.nativeRefreshTask
      for _ in 0..<100 {
        if model.nativeRecovery.attempts.count == 1 { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertEqual(model.nativeRecovery.attempts.count, 1)
      view.suspendNativePlayback()
      await refresh?.value
      XCTAssertEqual(resolves, 1)
      XCTAssertNil(model.nativeHLS)
      XCTAssertNil(model.errorMessage)
      XCTAssertEqual(model.player.rate, 0)
    }
  }

  func testSuspendedStreamThatEndedShowsOfflineInsteadOfRetry() async {
    await withModel(loadStreamStatus: { _ in .offline }) { model, view in
      view.suspendNativePlayback()
      view.refreshNativeAfterSuspension { throw PlaybackError.offline }
      await model.nativeRefreshTask?.value
      XCTAssertTrue(model.isOffline)
      XCTAssertFalse(model.isLoading)
      XCTAssertFalse(model.nativeNeedsRefresh)
      XCTAssertNil(model.errorMessage)
    }
  }

  func testSuspendedStreamStatusCannotReplaceAnotherChannel() async {
    let gate = OfflineStatusReplyGate()
    await withModel(loadStreamStatus: { _ in await gate.load() }) { model, view in
      view.suspendNativePlayback()
      view.refreshNativeAfterSuspension { throw PlaybackError.http(404) }
      let refresh = model.nativeRefreshTask
      for _ in 0..<100 {
        if await gate.isWaiting { break }
        try? await Task.sleep(for: .milliseconds(5))
      }
      let waiting = await gate.isWaiting
      XCTAssertTrue(waiting)
      model.activeChannel = "replacement"
      await gate.reply(.offline)
      await refresh?.value
      XCTAssertFalse(model.isOffline)
      XCTAssertNil(model.errorMessage)
    }
  }

  func testFailedInitialResolveChecksStatusEvenForHTTPError() async {
    let model = PlayerModel(loadStreamStatus: { _ in .offline },
                            resolveLivePlayback: { _ in throw PlaybackError.http(404) })
    model.activeChannel = "fixture"
    model.player.isMuted = true
    let view = PlayerView(channel: "fixture", auth: TwitchAuthSession(), model: model)
    await view.load(maxAttempts: 1)
    XCTAssertTrue(model.isOffline)
    XCTAssertNil(model.errorMessage)
  }

  func testPermanentForegroundResolveErrorsDoNotRetry() async {
    let errors: [Error] = [PlaybackError.http(401), PlaybackError.offline,
      URLError(.serverCertificateUntrusted), URLError(.cancelled)]
    for error in errors {
      await withModel { model, view in
        var resolves = 0
        view.suspendNativePlayback()
        view.refreshNativeAfterSuspension {
          resolves += 1
          throw error
        }
        await model.nativeRefreshTask?.value
        XCTAssertEqual(resolves, 1)
        XCTAssertTrue(model.nativeRecovery.attempts.isEmpty)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isOffline)
        XCTAssertNotEqual(model.errorMessage, PlaybackError.offline.localizedDescription)
        XCTAssertNil(model.nativeHLS)
      }
    }
  }

  func testForegroundFailureForAnOldChannelCannotRetryOrSetTheNewChannelError() async throws {
    try await withModel { model, view in
      var continuation: CheckedContinuation<StreamPlayback, Error>?
      view.suspendNativePlayback()
      view.refreshNativeAfterSuspension {
        try await withCheckedThrowingContinuation { continuation = $0 }
      }
      let refresh = model.nativeRefreshTask
      for _ in 0..<100 {
        if continuation != nil { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertNotNil(continuation)
      model.activeChannel = "different-channel"
      continuation?.resume(throwing: URLError(.networkConnectionLost))
      await refresh?.value
      XCTAssertTrue(model.nativeRecovery.attempts.isEmpty)
      XCTAssertNil(model.errorMessage)
      XCTAssertNil(model.nativeHLS)
    }
  }

  func testPinnedVideoKeepsNativeEngineAcrossCreationAndFreshSourceRetry() async throws {
    try await withModel { model, view in
      let master = URL(string: "https://example.invalid/master.m3u8")!
      let video = StreamQuality(
        id: "720p60", name: "720p60",
        url: URL(string: "https://example.invalid/720.m3u8")!, isAudioOnly: false,
        bitrate: 3_400_000)
      view.playback = StreamPlayback(master: master, qualities: [video])
      view.preferredQuality = video.name
      view.replacePlaybackItem(with: view.makeItem(url: video.url))
      XCTAssertTrue(model.isUsingNativeHLS)
      XCTAssertEqual(model.nativeHLS?.sourceURL, video.url)
      XCTAssertEqual(model.player.currentItem?.preferredForwardBufferDuration, 3)
      XCTAssertEqual(view.qualityEngineStatus, "Preparing Native LL-HLS")
      let fresh = StreamQuality(
        id: video.id, name: video.name,
        url: URL(string: "https://example.invalid/fresh-720.m3u8")!, isAudioOnly: false,
        bitrate: video.bitrate)
      view.recoverNativeHLS(.timeout) { StreamPlayback(master: master, qualities: [fresh]) }
      await model.nativeRefreshTask?.value
      XCTAssertTrue(model.isUsingNativeHLS)
      XCTAssertNil(model.nativeFallbackReason)
      XCTAssertEqual(model.nativeHLS?.sourceURL, fresh.url)
      XCTAssertEqual(view.preferredQuality, video.name)
      XCTAssertEqual(model.player.rate, 0)
    }
  }

  func testAudioOnlyDoesNotEnterVideoPartIndexer() async {
    await withModel { model, view in
      let url = URL(string: "https://example.invalid/audio.m3u8")!
      let audio = StreamQuality(
        id: "audio_only", name: "Audio Only", url: url,
        isAudioOnly: true, bitrate: 160_000)
      view.playback = StreamPlayback(master: url, qualities: [audio])
      view.preferredQuality = audio.name
      view.replacePlaybackItem(with: view.makeItem(url: url))
      XCTAssertFalse(model.isUsingNativeHLS)
      XCTAssertNil(model.nativeHLS)
    }
  }

  func testNativeFrameObserverControlKeepsEngineAutoAndBufferPolicy() async throws {
    try await withModel { model, view in
      let master = URL(string: "https://example.invalid/master.m3u8")!
      view.playback = StreamPlayback(master: master, qualities: [])
      let normal = view.makeItem(url: master, diagnosticEnvironment: [:])
      view.replacePlaybackItem(with: normal)
      let engine = try XCTUnwrap(model.nativeHLS)
      let player = model.player
      let output = try XCTUnwrap(model.playerItemVideoOutput)
      XCTAssertTrue(normal.outputs.contains(output))

      let control = view.makeItem(url: master,
        diagnosticEnvironment: ["STROZZ_NATIVE_FRAME_OBSERVER": "off"])
      view.replacePlaybackItem(with: control)
      XCTAssertNil(model.playerItemVideoOutput)
      XCTAssertTrue(control.outputs.isEmpty)
      XCTAssertFalse(normal.outputs.contains(output), "The outgoing observer must also detach")
      XCTAssertTrue(model.nativeHLS === engine)
      XCTAssertTrue(model.player === player)
      XCTAssertTrue(model.isUsingNativeHLS)
      XCTAssertEqual((control.asset as? AVURLAsset)?.url.scheme, NativeLowLatencyHLS.scheme)
      XCTAssertEqual(control.preferredForwardBufferDuration, normal.preferredForwardBufferDuration)
      XCTAssertEqual(control.preferredMaximumResolution, normal.preferredMaximumResolution)
      XCTAssertEqual(control.preferredPeakBitRate, normal.preferredPeakBitRate)
      XCTAssertEqual(view.selectedQualityOption, LivePlaybackProfile.nativeLowLatency.pickerLabel)
      XCTAssertTrue(model.nativeRecovery.attempts.isEmpty)
      XCTAssertNil(model.nativeFallbackReason)

      let restored = view.makeItem(url: master, diagnosticEnvironment: [:])
      XCTAssertNotNil(model.playerItemVideoOutput, "No persisted setting may keep the control enabled")
      XCTAssertEqual(restored.outputs.count, 1)
    }
  }

  func testNativeFrameObserverControlDoesNotDisableAudioOnlyObservation() async {
    await withModel { model, view in
      let url = URL(string: "https://example.invalid/audio.m3u8")!
      let audio = StreamQuality(id: "audio_only", name: "Audio Only",
        url: url, isAudioOnly: true, bitrate: 160_000)
      view.playback = StreamPlayback(master: url, qualities: [audio])
      view.preferredQuality = audio.name
      let item = view.makeItem(url: url,
        diagnosticEnvironment: ["STROZZ_NATIVE_FRAME_OBSERVER": "off"])
      XCTAssertFalse(model.isUsingNativeHLS)
      XCTAssertNotNil(model.playerItemVideoOutput)
      XCTAssertEqual(item.outputs.count, 1)
    }
  }

  func testControlledAutoQualityUsesDecoderPixelsRatherThanStaticMovieMetadata() async {
    await withModel { model, view in
      let master = URL(string: "https://example.invalid/master.m3u8")!
      let low = StreamQuality(id: "480", name: "480p",
        url: URL(string: "https://example.invalid/480.m3u8")!, isAudioOnly: false, bitrate: 1_400_000)
      let source = StreamQuality(id: "source", name: "1080p60 (Source)",
        url: URL(string: "https://example.invalid/source.m3u8")!, isAudioOnly: false, bitrate: 9_000_000)
      view.playback = StreamPlayback(master: master, qualities: [low, source])
      model.nativeControlledAuto = true
      model.playbackTelemetry.beginSession(channel: "fixture", playbackMode: "live")
      defer { model.playbackTelemetry.endSession(reason: "test") }
      model.playbackTelemetry.videoFrameObserved(size: CGSize(width: 1920, height: 1080))
      XCTAssertEqual(view.computeResolvedQualityName(), "1080p60")
      model.playbackTelemetry.videoFrameObserved(size: CGSize(width: 852, height: 480))
      XCTAssertEqual(view.computeResolvedQualityName(), "480p")
    }
  }

  func testDecodeRecoveryUsesNativeSourceWithoutPersistingQualityOrSpendingRetryBudget() async throws {
    try await withModel { model, view in
      let master = URL(string: "https://example.invalid/master.m3u8")!
      let lower = StreamQuality(id: "480", name: "480p",
        url: URL(string: "https://example.invalid/480.m3u8")!, isAudioOnly: false, bitrate: 1000)
      let source = StreamQuality(id: "source", name: "1080p50 (Source)",
        url: URL(string: "https://example.invalid/source.m3u8")!, isAudioOnly: false, bitrate: 8000)
      view.playback = StreamPlayback(master: master, qualities: [lower, source])
      view.replacePlaybackItem(with: view.makeItem(url: master))
      XCTAssertTrue(view.recoverUndecodableVideo())
      XCTAssertTrue(model.isUsingNativeHLS)
      XCTAssertEqual(model.nativeHLS?.sourceURL, source.url)
      XCTAssertEqual(view.preferredQuality, source.name)
      XCTAssertEqual(UserDefaults.standard.string(forKey: PersistenceKey.preferredQuality), "Auto")
      XCTAssertTrue(model.nativeRecovery.attempts.isEmpty)
      XCTAssertTrue(view.qualityEngineStatus?.contains("Using \(source.name)") == true)
      XCTAssertTrue(model.player.isMuted)
      XCTAssertEqual(model.player.rate, 0)
      XCTAssertFalse(view.recoverUndecodableVideo(), "Never repeatedly retry the same undecodable source")

      let fresh = StreamQuality(id: source.id, name: source.name,
        url: URL(string: "https://example.invalid/fresh-source.m3u8")!, isAudioOnly: false, bitrate: source.bitrate)
      view.recoverNativeHLS(.timeout) { StreamPlayback(master: master, qualities: [lower, fresh]) }
      await model.nativeRefreshTask?.value
      XCTAssertEqual(model.nativeHLS?.sourceURL, fresh.url)
      XCTAssertEqual(view.preferredQuality, source.name)
      view.resetDiagnostics()
      XCTAssertEqual(view.preferredQuality, "Auto", "A new stream resumes the viewer's saved preference")
      XCTAssertFalse(model.triedDecodeRecovery)
    }
  }

  func testQualitySwitchKeepsCurrentItemUntilFreshMasterSucceeds() async throws {
    let fresh = URL(string: "https://example.invalid/new-master.m3u8")!
    let source = StreamQuality(id: "source", name: "1080p", url: fresh.appendingPathComponent("source"),
      isAudioOnly: false, bitrate: 8000)
    for (rejected, stale) in [(true, false), (false, true), (false, false)] {
      try await withModel(resolveLivePlayback: { _ in
        if rejected { throw PlaybackError.http(403) }
        return StreamPlayback(master: fresh, qualities: [source])
      }) { model, view in
        let old = model.currentSourceURL!
        view.playback = StreamPlayback(master: old, qualities: [source])
        view.preferredQuality = source.name
        let item = PausedReadyNativeItem(url: old)
        model.player.replaceCurrentItem(with: item)
        view.selectQuality(at: 0)
        XCTAssertTrue(item === model.player.currentItem)
        XCTAssertEqual(view.preferredQuality, source.name)
        if stale { model.nativePositionIntent = UUID() }
        await model.qualitySwitchTask?.value
        XCTAssertEqual(item === model.player.currentItem, rejected || stale)
        XCTAssertEqual(view.preferredQuality, rejected || stale ? source.name : "Auto")
        XCTAssertEqual(model.currentSourceURL, rejected || stale ? old : fresh)
        XCTAssertEqual(model.player.rate, 0)
      }
    }
  }

  func testRouteResumeRespectsViewerAndSystemPauses() async {
    await withModel { model, view in
      model.nativeStartupComplete = true
      model.isLoading = false
      view.didRequestPlayback = true
      model.player.isMuted = false
      XCTAssertFalse(view.canResumeAfterRouteChange)
      model.isUserPaused = false
      XCTAssertTrue(view.canResumeAfterRouteChange)
      model.audioInterrupted = true
      XCTAssertFalse(view.canResumeAfterRouteChange)
      model.audioInterrupted = false
      model.isScrubbing = true
      XCTAssertFalse(view.canResumeAfterRouteChange)
    }
  }

  func testManualQualityChoiceClearsTheDecodeRecoveryOverride() async {
    await withModel { model, view in
      let url = URL(string: "https://example.invalid/video.m3u8")!
      let source = StreamQuality(id: "source", name: "1080p", url: url, isAudioOnly: false, bitrate: 8000)
      view.playback = StreamPlayback(master: url, qualities: [source])
      model.decodeRecoveryQualityID = source.id
      model.triedDecodeRecovery = true
      view.selectQuality(at: 0)
      XCTAssertNil(model.decodeRecoveryQualityID)
      XCTAssertFalse(model.triedDecodeRecovery)
      XCTAssertEqual(view.preferredQuality, "Auto")
    }
  }

  func testMasterFallbackForAnUnavailableSavedQualityStillUsesNative() async {
    await withModel { model, view in
      let master = URL(string: "https://example.invalid/master.m3u8")!
      view.playback = StreamPlayback(master: master, qualities: [])
      view.preferredQuality = "Unavailable previous quality"
      view.replacePlaybackItem(with: view.makeItem(url: master))
      XCTAssertTrue(model.isUsingNativeHLS)
      XCTAssertEqual(model.nativeHLS?.sourceURL, master)
    }
  }

  func testDuplicateFailuresCoalesceAndLatestPauseIsPreserved() async throws {
    try await withModel { model, view in
      model.isUserPaused = false
      var continuation: CheckedContinuation<StreamPlayback, Never>?
      view.recoverNativeHLS(.unavailable) {
        await withCheckedContinuation { continuation = $0 }
      }
      for _ in 0..<100 {
        if continuation != nil { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertNotNil(continuation)
      view.recoverNativeHLS(.timeout) { XCTFail("A duplicate must not start another resolver"); throw URLError(.cancelled) }
      XCTAssertEqual(model.nativeRecovery.attempts.count, 1)
      model.isUserPaused = true
      model.nativePositionIntent = UUID()
      continuation?.resume(returning: StreamPlayback(master: URL(string: "https://example.invalid/new.m3u8")!, qualities: []))
      await model.nativeRefreshTask?.value
      XCTAssertNil(model.nativeFallbackReason)
      XCTAssertTrue(model.isUserPaused)
      XCTAssertEqual(model.player.rate, 0)
    }
  }

  func testCancelledRetryCannotResurrectDismissedPlayback() async throws {
    try await withModel { model, view in
      var continuation: CheckedContinuation<StreamPlayback, Never>?
      view.recoverNativeHLS(.timeout) {
        await withCheckedContinuation { continuation = $0 }
      }
      for _ in 0..<100 {
        if continuation != nil { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertNotNil(continuation)
      view.replacePlaybackItem(with: nil)
      continuation?.resume(returning: StreamPlayback(master: URL(string: "https://example.invalid/stale.m3u8")!, qualities: []))
      await model.nativeRefreshTask?.value
      XCTAssertNil(model.player.currentItem)
      XCTAssertNil(model.nativeHLS)
      XCTAssertFalse(model.isUsingNativeHLS)
    }
  }

  func testForegroundRestoreFailureStartsLiveWithoutASecondPlayCommand() async {
    await withModel { model, view in
      let item = FailedRestoreItem(url: URL(fileURLWithPath: "/unavailable-position.m3u8"))
      model.player.replaceCurrentItem(with: item)
      model.pinnedToLive = false
      let old = Date().addingTimeInterval(-49 * 60)
      model.nativeResumePosition = old
      let intent = model.nativePositionIntent
      defer { view.cancelNativeStartup() }
      await view.restoreNativePosition(old, item: item, generation: model.nativeGeneration,
        intent: intent, resumeLiveIfUnavailable: true)
      XCTAssertNil(model.errorMessage)
      XCTAssertNil(model.nativeResumePosition)
      XCTAssertNotEqual(model.nativePositionIntent, intent)
      XCTAssertFalse(model.isUserPaused)
      XCTAssertTrue(model.pinnedToLive)
      XCTAssertTrue(view.didRequestPlayback)
      XCTAssertNotNil(model.nativeStartupTask)
    }
  }

  func testStartupWaitAcceptsPausedNativeReplacementWithoutRetryingOrPlaying() async {
    await withModel { model, view in
      let item = PausedReadyNativeItem(url: URL(fileURLWithPath: "/nonexistent-paused-native.m3u8"))
      model.nativeNeedsRefresh = true
      model.nativeRefreshTask = Task { @MainActor in
        model.player.replaceCurrentItem(with: item)
        model.nativeNeedsRefresh = false
      }
      let started = await view.waitForPlaybackStart()
      XCTAssertTrue(started)
      XCTAssertTrue(model.player.currentItem === item)
      XCTAssertEqual(model.player.rate, 0)
      XCTAssertNil(model.nativeFallbackReason)
    }
  }

  func testUnsupportedAndRepeatedFailuresStopWithNativeRetryInsteadOfStandardPlayback() async {
    await withModel { model, view in
      XCTAssertTrue(model.nativeRecovery.takeRetry(for: .unavailable))
      XCTAssertTrue(model.nativeRecovery.takeRetry(for: .timeout))
      view.recoverNativeHLS(.unavailable) { XCTFail("Budget exhausted"); throw URLError(.cancelled) }
      XCTAssertFalse(model.isUsingNativeHLS)
      XCTAssertEqual(model.nativeFallbackReason, NativeHLSError.unavailable.rawValue)
      XCTAssertNil(model.player.currentItem)
      XCTAssertNil(model.nativeHLS)
      XCTAssertTrue(view.errorMessage?.contains("Native playback failed") == true)
      XCTAssertEqual(view.qualityOptions, [LivePlaybackProfile.nativeLowLatency.pickerLabel])
    }

    await withModel { model, view in
      view.recoverNativeHLS(.transportCodec) { XCTFail("Unsupported codec"); throw URLError(.cancelled) }
      XCTAssertFalse(model.isUsingNativeHLS)
      XCTAssertEqual(model.nativeFallbackReason, NativeHLSError.transportCodec.rawValue)
      XCTAssertTrue(model.nativeRecovery.attempts.isEmpty)
      XCTAssertNil(model.player.currentItem)
      XCTAssertNotNil(view.errorMessage)
    }
  }

  func testExplicitQualityChoiceRestartsNativeAfterTerminalFailure() async {
    await withModel { model, view in
      let url = URL(string: "https://example.invalid/manual-retry.m3u8")!
      view.playback = StreamPlayback(master: url, qualities: [])
      view.recoverNativeHLS(.unsupported)
      XCTAssertNil(model.player.currentItem)
      view.selectQuality(at: 0)
      XCTAssertNil(model.nativeFallbackReason)
      XCTAssertNil(view.errorMessage)
      XCTAssertTrue(model.isUsingNativeHLS)
      XCTAssertEqual((model.player.currentItem?.asset as? AVURLAsset)?.url.scheme, NativeLowLatencyHLS.scheme)
    }
  }
}

private final class FailedRestoreItem: AVPlayerItem, @unchecked Sendable {
  override var status: AVPlayerItem.Status { .failed }
}

private final class PausedReadyNativeItem: AVPlayerItem, @unchecked Sendable {
  override var status: AVPlayerItem.Status { .readyToPlay }
}

private actor OfflineStatusReplyGate {
  private var continuation: CheckedContinuation<StreamLiveStatus, Never>?
  var isWaiting: Bool { continuation != nil }

  func load() async -> StreamLiveStatus {
    await withCheckedContinuation { continuation = $0 }
  }

  func reply(_ status: StreamLiveStatus) {
    continuation?.resume(returning: status)
    continuation = nil
  }
}
