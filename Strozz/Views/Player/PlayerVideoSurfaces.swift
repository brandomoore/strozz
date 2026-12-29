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

/// Transfer the actual compositing layer, not a second decoder or a snapshot.
/// The preview rendition stays muted; AVKit still owns quality, DVR and audio.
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

  func finish() {
    guard !finished else { return }
    finished = true
    video.removeFromSuperlayer()
    video.player = nil
    preview.stop()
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
        let scale = start.width / bounds.width
        let transform = CGAffineTransform(translationX: start.midX - bounds.midX, y: start.midY - bounds.midY)
          .scaledBy(x: scale, y: scale)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = CATransform3DMakeAffineTransform(transform)
        animation.toValue = CATransform3DIdentity
        animation.duration = 0.3
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        video.add(animation, forKey: "expand")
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
