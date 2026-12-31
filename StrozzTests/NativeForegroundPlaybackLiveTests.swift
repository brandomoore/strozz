import AVKit
import SwiftUI
import XCTest
@testable import Strozz

@MainActor
final class NativeForegroundPlaybackLiveTests: XCTestCase {
  func testSilentPreviewStillRampsForegroundAudioAndRestoresVolume() async throws {
    let model = PlayerModel()
    model.player.isMuted = true
    model.player.volume = 0.65
    let preview = NativeLivePreview()
    let opening = OpeningPreview(preview: preview, video: AVPlayerLayer(), frame: .zero)
    defer { opening.finish() }
    model.prepareOpeningAudio()
    XCTAssertEqual(model.player.volume, 0)
    let handover = Task { try await opening.handOver(to: model) }
    try await Task.sleep(for: .milliseconds(120))
    XCTAssertTrue(preview.player.isMuted)
    XCTAssertGreaterThan(model.player.volume, 0)
    XCTAssertLessThan(model.player.volume, 0.65)
    try await handover.value
    XCTAssertEqual(model.player.volume, 0.65, accuracy: 0.001)
    XCTAssertTrue(model.player.isMuted)
  }

  func testColdOpenFadesOnceWithoutChangingResumeVolume() async {
    let model = PlayerModel()
    model.player.isMuted = true
    model.prepareOpeningAudio()
    XCTAssertEqual(model.player.volume, 0)
    await model.fadeInOpeningAudio(milliseconds: 60)
    XCTAssertEqual(model.player.volume, 1)
    model.player.volume = 0.4
    model.prepareOpeningAudio()
    XCTAssertEqual(model.player.volume, 0.4, accuracy: 0.001)
  }

  func testOptInFocusedCardExpandsWithoutReplacingItsVideo() async throws {
    guard ProcessInfo.processInfo.environment["STROZZ_TIME_LIVE_START"] == "1" else {
      throw XCTSkip("Enable STROZZ_TIME_LIVE_START=1 for muted preview handoff.")
    }
    let channels = try await RecommendationsService.fetchRecommendedChannels(limit: 12)
    let channel = try XCTUnwrap(channels.first)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    let registry = CardPreviewRegistry()
    let environment = AppEnvironment()
    func card(focused: Bool) -> some View {
      StreamChannelCard(channel: channel, isFocused: focused)
        .frame(width: 420, height: 320)
        .environment(\.cardPreviews, registry)
        .environment(environment)
    }
    let presenter = UIHostingController(rootView: card(focused: true))
    window.rootViewController = presenter
    window.makeKeyAndVisible()
    defer {
      registry.opening?.finish()
      window.isHidden = true
      window.rootViewController = nil
      previous?.makeKey()
    }
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertNil(registry.card)
    for _ in 0..<240 {
      if registry.card?.preview?.isReady == true, registry.card?.video.isReadyForDisplay == true,
        registry.card?.preview?.player.timeControlStatus == .playing { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    let source = try XCTUnwrap(registry.card)
    XCTAssertEqual(source.key, channel.channelKey)
    XCTAssertEqual(source.preview?.player.timeControlStatus, .playing)
    let item = try XCTUnwrap(source.preview?.player.currentItem)
    XCTAssertNil(registry.claim("kick:\(channel.login)"))
    let start = ContinuousClock.now
    let opening = try XCTUnwrap(registry.claim(channel.channelKey))
    XCTAssertNil(registry.claim(channel.channelKey))
    let model = PlayerModel()
    model.player.isMuted = true
    model.player.volume = 0.7
    let view = PlayerView(channel: channel.login, auth: environment.auth, openingPreview: opening, model: model)
    let host = UIHostingController(rootView: view.environment(environment))
    host.modalPresentationStyle = .fullScreen
    presenter.present(host, animated: false)
    for _ in 0..<150 {
      if opening.video.superlayer !== source.layer, opening.video.superlayer != nil,
        opening.video.animation(forKey: "expand") == nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    print("LIVE_EXPANSION \(start.duration(to: .now))")
    XCTAssertLessThan(start.duration(to: .now), .milliseconds(1500))
    XCTAssertTrue(opening.video === source.video)
    XCTAssertTrue(opening.video.isReadyForDisplay)
    XCTAssertTrue(opening.preview.player.currentItem === item)
    XCTAssertTrue(opening.preview.player.isMuted)
    XCTAssertEqual(model.player.volume, 0)
    XCTAssertGreaterThan(opening.video.bounds.width, opening.frame.width)
    for _ in 0..<150 {
      if opening.finished { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(opening.finished)
    XCTAssertEqual(model.player.volume, 0.7, accuracy: 0.001)
    XCTAssertNil(opening.preview.player.currentItem)
    XCTAssertTrue(opening.destination?.isReadyForDisplay == true)
    XCTAssertFalse(model.isLoading)
    XCTAssertTrue(opening.collapse())
    let live = try XCTUnwrap(window.layer.sublayers?.compactMap { $0 as? AVPlayerLayer }.last)
    XCTAssertEqual(live.frame.midX, opening.frame.midX, accuracy: 1)
    XCTAssertEqual(live.frame.midY, opening.frame.midY, accuracy: 1)
    XCTAssertEqual(live.frame.width, opening.frame.width, accuracy: 1)
    let fullscreenPlayer = model.player
    let fullscreenItem = try XCTUnwrap(fullscreenPlayer.currentItem)
    let position = fullscreenItem.currentTime().seconds
    registry.returnToCard(channel.channelKey, model: model, opening: opening)
    XCTAssertNil(registry.takeReturningPreview(for: "neighbor"))
    XCTAssertTrue(fullscreenPlayer.currentItem === fullscreenItem)
    XCTAssertTrue(fullscreenPlayer.isMuted)
    presenter.dismiss(animated: false)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertTrue(live.player === fullscreenPlayer)
    XCTAssertTrue(live.isReadyForDisplay)
    XCTAssertNotNil(live.animation(forKey: "collapse"))
    try await Task.sleep(for: .milliseconds(450))
    XCTAssertNil(live.superlayer)
    let returned = try XCTUnwrap(registry.card?.preview)
    XCTAssertTrue(returned.player === fullscreenPlayer)
    XCTAssertTrue(returned.player.currentItem === fullscreenItem)
    XCTAssertTrue(returned.player.isMuted)
    XCTAssertTrue(registry.card?.video.isReadyForDisplay == true)
    try await Task.sleep(for: .seconds(3))
    XCTAssertGreaterThan(fullscreenItem.currentTime().seconds, position + 2)
    presenter.rootView = card(focused: false)
    for _ in 0..<50 where fullscreenPlayer.currentItem != nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertNil(fullscreenPlayer.currentItem)
  }

  func testOptInSelectionToVisibleLiveVideo() async throws {
    guard ProcessInfo.processInfo.environment["STROZZ_TIME_LIVE_START"] == "1" else {
      throw XCTSkip("Enable STROZZ_TIME_LIVE_START=1 for muted live startup timing.")
    }
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    let presenter = UIViewController()
    window.rootViewController = presenter
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      window.rootViewController = nil
      previous?.makeKey()
    }
    let environment = AppEnvironment()
    let channels = try await RecommendationsService.fetchRecommendedChannels(limit: 12)
    XCTAssertGreaterThanOrEqual(channels.count, 3)
    for channel in channels.prefix(3) {
      for preResolved in [false, true] {
        if preResolved { _ = try await PlaybackService.previewHLSURL(for: channel.login) }
        let start = ProcessInfo.processInfo.systemUptime
        let model = PlayerModel()
        model.player.isMuted = true
        let view = PlayerView(channel: channel.login, auth: environment.auth, model: model)
        let host = UIHostingController(rootView: view.environment(environment))
        host.modalPresentationStyle = .fullScreen
        var presented = false
        presenter.present(host, animated: true) { presented = true }
        var resolved: Double?
        var ready: Double?
        var visible: Double?
        while ProcessInfo.processInfo.systemUptime - start < 15 {
          let elapsed = ProcessInfo.processInfo.systemUptime - start
          if resolved == nil, model.playback != nil { resolved = elapsed }
          if ready == nil, videoController(in: host)?.isReadyForDisplay == true { ready = elapsed }
          if presented, ready != nil, !model.isLoading, model.nativeStartupComplete,
            model.player.timeControlStatus == .playing, videoController(in: host)?.isReadyForDisplay == true {
            visible = elapsed
            break
          }
          if model.errorMessage != nil || model.isOffline { break }
          try await Task.sleep(for: .milliseconds(10))
        }
        print("LIVE_TIMING \(channel.login) preResolved=\(preResolved) resolved=\(resolved ?? -1) ready=\(ready ?? -1) visible=\(visible ?? -1)")
        XCTAssertNotNil(visible)
        model.player.pause()
        await withCheckedContinuation { done in
          presenter.dismiss(animated: false) { done.resume() }
        }
      }
    }
  }

  func testOptInForegroundRecreatesAudioOwnerAndPreservesPausedPosition() async throws {
    #if targetEnvironment(simulator)
    guard ProcessInfo.processInfo.environment["STROZZ_NATIVE_FOREGROUND_PROBE"] == "1",
      let channel = ProcessInfo.processInfo.environment["STROZZ_CATCH_UP_LIVE_CHANNEL"] else {
      throw XCTSkip("Set STROZZ_NATIVE_FOREGROUND_PROBE=1 and a live channel for foreground verification.")
    }
    let environment = AppEnvironment()
    let model = PlayerModel()
    model.player.isMuted = true
    let suite = "NativeForeground.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.set("Auto", forKey: PersistenceKey.preferredQuality)
    defaults.set(LivePlaybackProfile.nativeLowLatency.rawValue, forKey: PersistenceKey.livePlaybackProfile)
    defer { defaults.removePersistentDomain(forName: suite) }
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = try XCTUnwrap(scene.keyWindow)
    let previous = window.rootViewController
    let view = PlayerView(channel: channel, auth: environment.auth, model: model)
    let host = UIHostingController(rootView: view.environment(environment).defaultAppStorage(defaults))
    window.rootViewController = host
    defer {
      window.rootViewController = previous
      model.nativeRefreshTask?.cancel()
      model.channelMetadataTask?.cancel()
      view.cancelNativeStartup()
      view.stopLatencyMonitor()
      view.stopPlaybackWatchdog()
      model.nativeHLS?.stop()
      model.player.pause()
      model.player.replaceCurrentItem(with: nil)
    }
    try await waitForPlayback(model)
    XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
    XCTAssertEqual(AVAudioSession.sharedInstance().mode, .moviePlayback)
    let firstPlayer = model.player
    let firstSurface = try XCTUnwrap(videoController(in: host))
    let center = NotificationCenter.default
    center.post(name: UIApplication.didEnterBackgroundNotification, object: UIApplication.shared)
    XCTAssertNotNil(model.backgroundedAt)
    XCTAssertEqual(firstPlayer.rate, 0)
    center.post(name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), userInfo: [
      AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
    ])
    center.post(name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), userInfo: [
      AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
    ])
    center.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
    for _ in 0..<50 where model.backgroundedAt != nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNil(model.backgroundedAt)
    XCTAssertFalse(model.isUserPaused)
    await model.nativeRefreshTask?.value
    try await waitForPlayback(model)
    XCTAssertFalse(model.player === firstPlayer)
    XCTAssertFalse(model.audioInterrupted)
    XCTAssertNil(firstPlayer.currentItem)
    XCTAssertEqual(firstPlayer.rate, 0)
    XCTAssertTrue(model.player.isMuted, "A player replacement must not unmute the simulator")
    let secondSurface = try XCTUnwrap(videoController(in: host))
    XCTAssertFalse(firstSurface === secondSurface, "The AVKit rendering owner must also be recreated")
    XCTAssertTrue(secondSurface.player === model.player)
    let item = try XCTUnwrap(model.player.currentItem)
    XCTAssertGreaterThan(item.tracks.filter { $0.assetTrack?.mediaType == .audio && $0.isEnabled }.count, 0)
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [:])
    item.add(output)
    var frames = 0
    for _ in 0..<5 {
      try await Task.sleep(for: .seconds(1))
      if output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) != nil { frames += 1 }
    }
    XCTAssertGreaterThanOrEqual(frames, 4)

    let preResetPlayer = model.player
    NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereLostNotification, object: nil)
    for _ in 0..<50 {
      if model.mediaServicesUnavailable { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(model.mediaServicesUnavailable)
    XCTAssertEqual(model.player.rate, 0)
    // Simulate the session defaults being lost, without resetting the host's media service.
    try AVAudioSession.sharedInstance().setCategory(.soloAmbient, mode: .default)
    NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    try await waitForPlayback(model)
    XCTAssertFalse(model.player === preResetPlayer)
    XCTAssertNil(preResetPlayer.currentItem)
    XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
    XCTAssertEqual(AVAudioSession.sharedInstance().mode, .moviePlayback)
    XCTAssertTrue(model.player.isMuted)
    let resetSurface = try XCTUnwrap(videoController(in: host))
    XCTAssertFalse(resetSurface === secondSurface)
    XCTAssertTrue(resetSurface.player === model.player)
    XCTAssertGreaterThan(try XCTUnwrap(model.player.currentItem).tracks
      .filter { $0.assetTrack?.mediaType == .audio && $0.isEnabled }.count, 0)
    XCTAssertTrue(model.nativeRecovery.attempts.isEmpty)

    view.toggleRewindPlayPause()
    let pausedDate = try XCTUnwrap(model.player.currentItem?.currentDate())
    let secondPlayer = model.player
    model.beginPlaybackAbsence(.background, isVOD: false)
    model.backgroundedAt = Date()
    view.suspendNativePlayback(reason: "paused_foreground_probe")
    XCTAssertEqual(try XCTUnwrap(model.nativeResumePosition).timeIntervalSince(pausedDate), 0, accuracy: 0.1)
    view.handleAudioInterruption(Notification(name: AVAudioSession.interruptionNotification, userInfo: [
      AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
    ]))
    view.handleReturnToForeground()
    await model.nativeRefreshTask?.value
    XCTAssertFalse(model.audioInterrupted)
    XCTAssertNil(model.errorMessage)
    XCTAssertFalse(model.player === secondPlayer)
    XCTAssertNil(secondPlayer.currentItem)
    XCTAssertTrue(model.isUserPaused)
    XCTAssertEqual(model.player.rate, 0)
    XCTAssertTrue(model.player.isMuted)
    XCTAssertTrue(model.isUsingNativeHLS)
    let restoredDate = try XCTUnwrap(model.player.currentItem?.currentDate())
    XCTAssertEqual(restoredDate.timeIntervalSince(pausedDate), 0, accuracy: 1)
    XCTAssertTrue(model.nativeRecovery.attempts.isEmpty)
    let pausedPlayer = model.player
    view.handleMediaServicesReset()
    await model.nativeRefreshTask?.value
    XCTAssertFalse(model.player === pausedPlayer)
    XCTAssertTrue(model.player.isMuted)
    XCTAssertTrue(model.isUserPaused)
    XCTAssertEqual(model.player.rate, 0)
    XCTAssertEqual(try XCTUnwrap(model.player.currentItem?.currentDate()).timeIntervalSince(restoredDate),
      0, accuracy: 1)
    XCTAssertNil(model.errorMessage)

    model.beginPlaybackAbsence(.background, isVOD: false)
    model.backgroundedAt = Date()
    view.suspendNativePlayback()
    model.nativeResumePosition = restoredDate.addingTimeInterval(-49 * 60)
    view.handleReturnToForeground()
    await model.nativeRefreshTask?.value
    try await waitForPlayback(model)
    XCTAssertFalse(model.isUserPaused)
    XCTAssertTrue(model.pinnedToLive)
    XCTAssertTrue(model.player.isMuted)
    XCTAssertNil(model.nativeResumePosition)
    let liveDate = try XCTUnwrap(model.player.currentItem?.currentDate())
    XCTAssertLessThan(Date().timeIntervalSince(liveDate), 10)
    #else
    throw XCTSkip("Only run this foreground probe on an owned simulator.")
    #endif
  }

  private func waitForPlayback(_ model: PlayerModel) async throws {
    for _ in 0..<250 {
      if let error = model.errorMessage { XCTFail(error); throw URLError(.cannotDecodeContentData) }
      if model.nativeStartupComplete, model.player.timeControlStatus == .playing,
        model.playbackTelemetry.videoFrameAge.map({ $0 < 3 }) == true { return }
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTFail("Native playback did not resume with fresh video")
    throw URLError(.timedOut)
  }

  private func videoController(in controller: UIViewController) -> AVPlayerViewController? {
    if let video = controller as? AVPlayerViewController { return video }
    for child in controller.children {
      if let video = videoController(in: child) { return video }
    }
    return nil
  }
}
