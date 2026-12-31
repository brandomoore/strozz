import AVKit
import SwiftUI
import UIKit

/// AVPlayer host that is intentionally non-interactive: Strozz handles all remote
/// input in SwiftUI and never lets AVKit consume transport/scrub commands.
private final class PassivePlayerViewController: AVPlayerViewController {
  override var canBecomeFirstResponder: Bool { false }
}

/// Hosts an embedded `AVPlayerViewController` with native controls disabled.
/// This keeps custom Strozz UI while preserving Apple's media rendering paths
/// better than a raw `AVPlayerLayer`.
struct VideoSurface: UIViewControllerRepresentable {
  let player: AVPlayer
  var openingPreview: OpeningPreview? = nil

  func makeUIViewController(context: Context) -> AVPlayerViewController {
    let controller = PassivePlayerViewController()
    openingPreview?.destination = controller
    controller.player = player
    controller.showsPlaybackControls = false
    controller.requiresLinearPlayback = true
    controller.allowsPictureInPicturePlayback = false
    controller.videoGravity = .resizeAspect
    // Keep output mode stable while toggling in-app layouts (chat on/off).
    controller.appliesPreferredDisplayCriteriaAutomatically = false
    // Prevent AVKit's internal gesture/press recognizers from handling Siri
    // Remote input (seek/scrub/skip). Strozz UI remains fully interactive.
    controller.view.isUserInteractionEnabled = false
    controller.view.backgroundColor = .black
    return controller
  }

  func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
    if controller.player !== player {
      controller.player = player
    }
    controller.showsPlaybackControls = false
    controller.requiresLinearPlayback = true
    controller.allowsPictureInPicturePlayback = false
    controller.videoGravity = .resizeAspect
    controller.appliesPreferredDisplayCriteriaAutomatically = false
    controller.view.isUserInteractionEnabled = false
  }
}

/// Only the focused card registers, after the existing preview delay. Read its
/// geometry on selection, never while the focus engine is scrolling the rails.
@MainActor
final class CardPreviewRegistry {
  weak var card: CardPreviewHost?
  weak var opening: OpeningPreview?
  private var returning: (key: String, preview: NativeLivePreview)?

  func returnToCard(_ key: String, model: PlayerModel, opening: OpeningPreview?) {
    let preview: NativeLivePreview
    if let opening, !opening.finished, opening.preview.player.timeControlStatus == .playing {
      preview = opening.releaseToCard()
    } else {
      guard model.isUsingNativeHLS, model.nativeStartupComplete,
        let engine = model.nativeHLS, let item = model.player.currentItem,
        model.player.timeControlStatus == .playing, !model.player.isExternalPlaybackActive,
        let output = model.playerItemVideoOutput, item.outputs.contains(output) else { return }
      // Fence callbacks from the old origin before fullscreen teardown touches
      // the model. Only the card now owns the playing item and its frame tap.
      model.nativeGeneration = UUID()
      model.nativeHLS = nil
      model.playerItemVideoOutput = nil
      preview = NativeLivePreview(returning: model.player, engine: engine, item: item, output: output)
      model.player = AVPlayer()
    }
    returning?.preview.stop()
    returning = (key, preview)
    // Focus restoration may never arrive (e.g. the card left the live row).
    Task {
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      guard returning?.preview === preview else { return }
      returning = nil
      preview.stop()
    }
  }

  func takeReturningPreview(for key: String) -> NativeLivePreview? {
    // tvOS can briefly focus a neighbor while dismissing the player.
    guard let pending = returning, key == pending.key else { return nil }
    returning = nil
    guard pending.preview.isReady else {
      pending.preview.stop()
      return nil
    }
    opening = nil
    return pending.preview
  }

  func claim(_ key: String) -> OpeningPreview? {
    guard let card, card.key == key, let window = card.window,
      let preview = card.preview, preview.isReady, preview.player.timeControlStatus == .playing,
      card.video.player === preview.player, card.video.isReadyForDisplay else { return nil }
    let frame = card.convert(card.bounds, to: window)
    guard frame.intersects(window.bounds) else { return nil }
    let handoff = OpeningPreview(preview: preview, video: card.video, frame: frame)
    self.card = nil
    opening = handoff
    return handoff
  }
}

final class CardPreviewHost: UIView {
  weak var preview: NativeLivePreview?
  var key = ""
  let video = AVPlayerLayer()

  override func layoutSubviews() {
    super.layoutSubviews()
    if video.superlayer === layer { video.frame = bounds }
  }
}

struct CardPreviewSurface: UIViewRepresentable {
  let preview: NativeLivePreview
  let key: String
  let registry: CardPreviewRegistry?
  let cornerRadius: CGFloat

  func makeUIView(context: Context) -> CardPreviewHost {
    let host = CardPreviewHost()
    host.isUserInteractionEnabled = false
    host.video.cornerCurve = .continuous
    host.video.masksToBounds = true
    host.layer.addSublayer(host.video)
    return host
  }

  func updateUIView(_ host: CardPreviewHost, context: Context) {
    guard host.video.superlayer === host.layer, registry?.opening?.preview !== preview else { return }
    host.preview = preview
    host.key = key
    host.video.cornerRadius = cornerRadius
    if host.video.player !== preview.player { host.video.player = preview.player }
    registry?.card = host
  }
}

extension AVPlayer {
  @MainActor
  func fadePreviewVolume(to target: Float, milliseconds: Int, whileActive: () -> Bool = { true }) async throws {
    let start = volume
    let steps = max(1, milliseconds / 20)
    for step in 1...steps {
      try await Task.sleep(for: .milliseconds(20))
      try Task.checkCancellation()
      guard whileActive() else { return }
      volume = start + (target - start) * Float(step) / Float(steps)
    }
  }
}

/// Transfer the actual compositing layer, not a second decoder or a snapshot.
/// Only one rendition is audible while AVKit takes over quality and DVR.
@MainActor
@Observable
final class OpeningPreview {
  let preview: NativeLivePreview
  let video: AVPlayerLayer
  let frame: CGRect
  @ObservationIgnored weak var destination: AVPlayerViewController?
  private(set) var finished = false

  init(preview: NativeLivePreview, video: AVPlayerLayer, frame: CGRect) {
    self.preview = preview
    self.video = video
    self.frame = frame
    // Also bound ownership if presentation is interrupted before the overlay mounts.
    Task {
      do { try await Task.sleep(for: .seconds(6)) } catch { return }
      finish()
    }
  }

  func handOver(to model: PlayerModel) async throws {
    let silentPreview = preview.player.isMuted
    if !silentPreview {
      try await preview.player.fadePreviewVolume(to: 0, milliseconds: 80)
      preview.player.isMuted = true
    }
    guard !finished, !model.isClosingWithFade else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 1
    fade.toValue = 0
    fade.duration = 0.12
    fade.isRemovedOnCompletion = false
    fade.fillMode = .forwards
    video.add(fade, forKey: "handover")
    await model.fadeInOpeningAudio(milliseconds: silentPreview ? 320 : 120)
  }

  func releaseToCard() -> NativeLivePreview {
    preview.muteForReturn()
    detach()
    return preview
  }

  private func detach() {
    finished = true
    video.removeFromSuperlayer()
    video.player = nil
  }

  func finish() {
    guard !finished else { return }
    detach()
    preview.stop()
  }

  /// Keep rendering from the same decoder above Home until focus is restored.
  func collapse() -> Bool {
    guard let destination,
      let view = destination.viewIfLoaded, !view.bounds.isEmpty, let window = view.window,
      let player = finished ? destination.player : preview.player,
      player.timeControlStatus == .playing
    else { return false }
    let live = AVPlayerLayer(player: player)
    if !finished, let parent = video.superlayer, let presentation = video.presentation() {
      live.frame = parent.convert(presentation.frame, to: window.layer)
    } else {
      live.frame = view.convert(view.bounds, to: window)
    }
    guard !live.frame.isEmpty else { return false }
    window.layer.addSublayer(live)
    let transform = Self.cardTransform(from: live.frame, to: frame)
    CATransaction.begin()
    CATransaction.setCompletionBlock {
      live.player = nil
      live.removeFromSuperlayer()
    }
    CATransaction.setDisableActions(true)
    live.transform = transform
    live.add(Self.animation(from: CATransform3DIdentity, to: transform), forKey: "collapse")
    CATransaction.commit()
    return true
  }

  static func cardTransform(from bounds: CGRect, to card: CGRect) -> CATransform3D {
    let scale = card.width / bounds.width
    let transform = CGAffineTransform(translationX: card.midX - bounds.midX, y: card.midY - bounds.midY)
      .scaledBy(x: scale, y: scale)
    return CATransform3DMakeAffineTransform(transform)
  }

  static func animation(from: CATransform3D, to: CATransform3D) -> CABasicAnimation {
    let animation = CABasicAnimation(keyPath: "transform")
    animation.fromValue = from
    animation.toValue = to
    animation.duration = 0.3
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    return animation
  }
}

struct ExpandingPreview: UIViewRepresentable {
  let opening: OpeningPreview
  let reduceMotion: Bool

  final class Host: UIView {
    var opening: OpeningPreview?
    var reduceMotion = false

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let opening, !opening.finished, let window, !bounds.isEmpty else { return }
      let video = opening.video
      let firstLayout = video.superlayer !== layer
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      if firstLayout { layer.addSublayer(video) }
      video.cornerRadius = 0
      video.frame = bounds
      if firstLayout && !reduceMotion {
        let start = convert(opening.frame, from: window)
        let transform = OpeningPreview.cardTransform(from: bounds, to: start)
        video.add(OpeningPreview.animation(from: transform, to: CATransform3DIdentity), forKey: "expand")
      }
      CATransaction.commit()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      setNeedsLayout()
    }
  }

  func makeUIView(context: Context) -> Host {
    let host = Host()
    host.opening = opening
    host.reduceMotion = reduceMotion
    host.isUserInteractionEnabled = false
    return host
  }

  func updateUIView(_ host: Host, context: Context) {}
}

/// A `UIView` whose backing layer *is* an `AVPlayerLayer`, so corner rounding is
/// applied on the exact layer that composites the video.
final class PlayerLayerHostView: UIView {
  override class var layerClass: AnyClass { AVPlayerLayer.self }
  var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Controls-free layer surface for preview tiles and the multiview diagnostic control.
///
/// Rounding an *ancestor* of the video — SwiftUI's `.clipShape` or an enclosing
/// `AVPlayerViewController` view layer — leaves a sub-pixel "bleed" at the
/// corners on tvOS, because the video composites in its own pass and isn't
/// affected by the ancestor's mask. Applying `cornerRadius` + `masksToBounds`
/// directly on the `AVPlayerLayer` clips the video at the layer that actually
/// renders it, which removes the fringe.
struct PreviewVideoSurface: UIViewRepresentable {
  let player: AVPlayer
  var cornerRadius: CGFloat = 0

  func makeUIView(context: Context) -> PlayerLayerHostView {
    let view = PlayerLayerHostView()
    view.backgroundColor = .black
    view.isUserInteractionEnabled = false
    view.playerLayer.player = player
    view.playerLayer.videoGravity = .resizeAspect
    apply(to: view)
    return view
  }

  func updateUIView(_ view: PlayerLayerHostView, context: Context) {
    if view.playerLayer.player !== player {
      view.playerLayer.player = player
    }
    view.playerLayer.videoGravity = .resizeAspect
    apply(to: view)
  }

  static func dismantleUIView(_ view: PlayerLayerHostView, coordinator: ()) {
    view.playerLayer.player = nil
  }

  private func apply(to view: PlayerLayerHostView) {
    let layer = view.playerLayer
    layer.cornerRadius = cornerRadius
    layer.cornerCurve = .continuous
    layer.masksToBounds = cornerRadius > 0
  }
}
