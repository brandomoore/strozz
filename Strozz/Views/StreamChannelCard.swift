import SwiftUI
import AVFoundation
import OSLog

struct StreamChannelCard: View {
  enum Layout {
    case rail(
      mediaWidth: CGFloat,
      mediaHeight: CGFloat,
      focusHorizontalInset: CGFloat,
      focusVerticalInset: CGFloat,
      cardCornerRadius: CGFloat,
      mediaCornerRadius: CGFloat
    )
    case grid(
      cardCornerRadius: CGFloat = CardMetrics.gridCardCornerRadius,
      mediaCornerRadius: CGFloat = CardMetrics.gridMediaCornerRadius,
      contentInset: CGFloat = CardMetrics.gridContentInset
    )

    var cardCornerRadius: CGFloat {
      switch self {
      case .rail(_, _, _, _, let cardCornerRadius, _):
        cardCornerRadius
      case .grid(let cardCornerRadius, _, _):
        cardCornerRadius
      }
    }

    var mediaCornerRadius: CGFloat {
      switch self {
      case .rail(_, _, _, _, _, let mediaCornerRadius):
        mediaCornerRadius
      case .grid(_, let mediaCornerRadius, _):
        mediaCornerRadius
      }
    }

    var focusHorizontalInset: CGFloat {
      switch self {
      case .rail(_, _, let focusHorizontalInset, _, _, _):
        focusHorizontalInset
      case .grid(_, _, let contentInset):
        contentInset
      }
    }

    var focusVerticalInset: CGFloat {
      switch self {
      case .rail(_, _, _, let focusVerticalInset, _, _):
        focusVerticalInset
      case .grid(_, _, let contentInset):
        contentInset
      }
    }

    var mediaWidth: CGFloat? {
      switch self {
      case .rail(let mediaWidth, _, _, _, _, _):
        mediaWidth
      case .grid:
        nil
      }
    }

    var mediaHeight: CGFloat? {
      switch self {
      case .rail(_, let mediaHeight, _, _, _, _):
        mediaHeight
      case .grid:
        nil
      }
    }

    var avatarSize: CGFloat {
      switch self {
      case .rail:
        CardMetrics.railAvatarSize
      case .grid:
        CardMetrics.gridAvatarSize
      }
    }

    var usesFocusedShadow: Bool {
      switch self {
      case .rail:
        true
      case .grid:
        false
      }
    }
  }

  let channel: FollowedChannel
  let isFocused: Bool
  var layout: Layout = .grid()
  var focusScale: CGFloat = AppLayout.focusedCardScale
  var showsGameName: Bool = false
  /// Optional decoration drawn on the thumbnail itself, sized to its exact frame
  /// and handed its resolved corner radius. Lets a caller (the multiview picker's
  /// selection ring and pick-order badge) hug the poster without having to guess
  /// the card's internal geometry, which differs per presentation.
  var mediaOverlay: ((CGFloat) -> AnyView)? = nil
  /// When provided, a press-and-hold context menu exposes "Watch".
  var onWatch: ((FollowedChannel) -> Void)? = nil
  /// When provided, a press-and-hold context menu exposes "Go to Channel".
  var onGoToChannel: ((FollowedChannel) -> Void)? = nil
  /// When provided, a press-and-hold context menu exposes "Not Interested",
  /// letting the viewer banish a recommendation they don't want to see.
  var onNotInterested: ((FollowedChannel) -> Void)? = nil

  @Environment(\.themePalette) private var palette
  @Environment(YouTubeConcurrentViewersService.self) private var viewers: YouTubeConcurrentViewersService?
  private var viewerCount: Int? { viewers?.total(for: channel) ?? channel.combinedViewerCount }
  @Environment(\.glassDisabled) private var glassDisabled
  @Environment(\.multiviewLineup) private var multiviewLineup
  @Environment(\.streamPreviewsEnabled) private var streamPreviewsEnabled
  @Environment(\.cardPreviews) private var cardPreviews
  @Environment(\.previewAudioEnabled) private var previewAudioEnabled
  @AppStorage(CardPresentation.storageKey) private var presentationRaw = CardPresentation.fallback.rawValue
  @State private var nativePreview: NativeLivePreview?
  private static let previewLogger = Logger(subsystem: "com.thatcube.Strozz", category: "native-preview")
  @State private var cachedPreviewURL: URL?
  private var shouldPreview: Bool { isFocused && streamPreviewsEnabled && channel.isLive }
  private var presentation: CardPresentation { CardPresentation.resolve(presentationRaw) }

  var body: some View {
    cardBody
      .overlay(alignment: .topTrailing) {
        if multiviewLineup?.contains(channel) == true {
          Icon(glyph: .check, size: 22)
            .foregroundStyle(palette.chromeOnOpaque)
            .padding(9)
            .background(palette.chromeOpaqueSurface, in: Circle())
            .padding(14)
            .allowsHitTesting(false)
        }
      }
      .task(id: shouldPreview) {
        if shouldPreview {
          await preparePreview()
        } else {
          stopPreviewPlayback()
        }
      }
      .onDisappear {
        stopPreviewPlayback()
        cachedPreviewURL = nil
      }
      .channelCardContextMenu(
        channel: channel,
        onWatch: onWatch,
        onGoToChannel: onGoToChannel,
        onNotInterested: onNotInterested,
        multiviewAvailable: multiviewLineup.map {
          !$0.entries.isEmpty || (channel.platform != .youtube && channel.isLive)
        } ?? false
      )
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(accessibilityLabel)
      .accessibilityValue(multiviewLineup?.contains(channel) == true ? "In multiview" : "")
      .accessibilityIdentifier("stream-card-\(channel.channelKey)")
      .observingCardViewers(for: channel)
  }

  @ViewBuilder
  private var cardBody: some View {
    switch presentation {
    case .framed:
      framedCard
    case .poster:
      posterCard
    }
  }

  private var framedCard: some View {
    VStack(alignment: .leading, spacing: CardMetrics.captionSpacing) {
      media
      caption
    }
    .padding(.horizontal, layout.focusHorizontalInset)
    .padding(.vertical, layout.focusVerticalInset)
    .frame(width: railCardWidth, alignment: .leading)
    .strozzLiquidGlassCard(
      cornerRadius: layout.cardCornerRadius,
      isFocused: isFocused,
      palette: palette
    )
    .shadow(
      color: Color.black.opacity(framedShadowOpacity),
      radius: framedShadowRadius,
      y: framedShadowY
    )
    .scaleEffect(isFocused ? focusScale : 1)
    .animation(AppLayout.focusScaleAnimation, value: isFocused)
  }

  private var posterCard: some View {
    VStack(alignment: .leading, spacing: CardMetrics.captionSpacing + CardMetrics.focusCaptionPush) {
      media
      caption
        .offset(y: isFocused ? 0 : -CardMetrics.focusCaptionPush)
    }
    .padding(.horizontal, layout.focusHorizontalInset)
    .frame(width: railCardWidth, alignment: .leading)
    .compositingGroup()
    .animation(AppLayout.focusScaleAnimation, value: isFocused)
  }

  private var caption: some View {
    HStack(alignment: .top, spacing: CardMetrics.avatarTextSpacing) {
      CachedAsyncImage(url: channel.profileImageURL) { image in
        image.resizable().scaledToFill()
      } placeholder: {
        Circle()
          .fill(Color.primary.opacity(0.14))
      }
      .frame(width: layout.avatarSize, height: layout.avatarSize)
      .clipShape(Circle())

      VStack(alignment: .leading, spacing: CardMetrics.captionLineSpacing) {
        HStack(spacing: 6) {
          ChannelPlatformIcons(channel: channel, size: 16)
          Text(channel.displayName).lineLimit(1, reservesSpace: true)
        }
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(usesLiftFocusedText ? palette.liftPrimaryText : Color.primary)
          .lineLimit(1, reservesSpace: true)

        Text(channel.title.isEmpty ? "No title" : channel.title)
          .font(.footnote)
          .foregroundStyle(usesLiftFocusedText ? palette.liftSecondaryText : Color.secondary)
          .lineLimit(
            presentation == .poster ? 1 : 2,
            reservesSpace: true
          )
          .frame(maxWidth: .infinity, alignment: .leading)

        if showsGameName || presentation == .poster {
          Text(channel.gameName.isEmpty ? " " : channel.gameName)
            .font(.caption2)
            .foregroundStyle(usesLiftFocusedText ? palette.liftSecondaryText : Color.secondary)
            .lineLimit(1, reservesSpace: true)
            .opacity(channel.gameName.isEmpty ? 0 : 1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// A single spoken description per card: name, live/offline state, title,
  /// game, and (when live) the viewer count — so VoiceOver reads one coherent
  /// sentence instead of disconnected avatar/name/title fragments.
  private var accessibilityLabel: Text {
    var parts: [String] = [channel.displayName]
    parts.append(channel.platform.title)
    if channel.platform != .kick, channel.kick != nil { parts.append("Kick") }
    if viewers?.hasYouTubeSimulcast(channel) == true { parts.append("YouTube") }
    parts.append(channel.isLive ? "Live" : "Offline")
    if !channel.title.isEmpty {
      parts.append(channel.title)
    }
    if !channel.gameName.isEmpty {
      parts.append(channel.gameName)
    }
    if channel.isLive, let viewerCount {
      parts.append("\(viewerCount) watching")
    }
    return Text(parts.joined(separator: ", "))
  }

  @ViewBuilder
  private var media: some View {
    // The placeholder color is the layout anchor; the thumbnail, preview, scrim
    // and badge are overlays so the media always sizes to the fixed 16:9 frame.
    // A `scaledToFill` thumbnail with a non-16:9 source (e.g. a 4:3 YouTube
    // hqdefault) overflows its bounds; as a ZStack sibling that overflow would
    // grow the stack taller than the frame, which then centers and clips it —
    // pushing the bottom-aligned LiveBadge off the visible thumbnail. As an
    // overlay it can't affect the anchor's size, so the badge stays in frame.
    Color.primary.opacity(0.08)
      .overlay {
        LiveThumbnail(url: channel.thumbnailURL, isLive: channel.isLive) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Color.clear
        }
      }
      .overlay {
        if let nativePreview {
          CardPreviewSurface(preview: nativePreview, key: channel.channelKey,
            registry: cardPreviews, cornerRadius: activeMediaCornerRadius)
            .id(ObjectIdentifier(nativePreview))
            .task(id: nativePreview.isReady && shouldPreview && previewAudioEnabled) {
              guard cardPreviews?.opening?.preview !== nativePreview else { return }
              let player = nativePreview.player
              guard nativePreview.isReady, !nativePreview.returnedFromPlayer, shouldPreview, previewAudioEnabled,
                ProcessInfo.processInfo.environment["STROZZ_MUTE_PLAYBACK"] != "1"
              else { player.isMuted = true; return }
              do {
                try Task.checkCancellation()
                try PlaybackAudioSession.activate()
                player.volume = 0
                player.isMuted = false
                try await player.fadePreviewVolume(to: 1, milliseconds: 400)
              } catch is CancellationError {
                if cardPreviews?.opening?.preview !== nativePreview { player.isMuted = true }
              } catch {
                Self.previewLogger.warning("Preview audio unavailable: \((error as NSError).code)")
              }
            }
            .opacity(nativePreview.isReady ? 1 : 0)
            .animation(.easeInOut(duration: 0.24), value: nativePreview.isReady)
            .transition(.opacity)
        }
      }
      .overlay {
        LinearGradient(
          colors: [Color.clear, Color.black.opacity(0.82)],
          startPoint: .top,
          endPoint: .bottom
        )
      }
      .overlay(alignment: .bottomLeading) {
        LiveBadge(isLive: channel.isLive, viewerCount: viewerCount)
          .padding(12)
      }
    .frame(width: layout.mediaWidth, height: layout.mediaHeight)
    .frame(maxWidth: layout.mediaWidth == nil ? .infinity : nil, alignment: .leading)
    .mediaAspectRatio(layout.mediaWidth == nil ? 16 / 9 : nil)
    .clipShape(RoundedRectangle(cornerRadius: activeMediaCornerRadius, style: .continuous))
    .strozzMediaEdge(cornerRadius: activeMediaCornerRadius)
    .strozzFocusHalo(
      cornerRadius: activeMediaCornerRadius,
      focusScale: focusScale,
      isFocused: presentation == .poster && isFocused
    )
    .overlay {
      if let mediaOverlay {
        mediaOverlay(activeMediaCornerRadius)
      }
    }
  }

  private var activeMediaCornerRadius: CGFloat {
    presentation == .poster ? layout.cardCornerRadius : layout.mediaCornerRadius
  }

  private var railCardWidth: CGFloat? {
    guard let mediaWidth = layout.mediaWidth else { return nil }
    return mediaWidth + (layout.focusHorizontalInset * 2)
  }

  private var usesLiftFocusedText: Bool {
    presentation == .framed
      && strozzUsesLiftFocusedText(isFocused: isFocused, glassDisabled: glassDisabled)
  }

  /// Focused drop-shadow strength. Light mode uses a softer shadow: against a
  /// light page the dark shadow otherwise muddies into the focused card's
  /// darkening tint, so the lift reads as a smudge rather than a float.
  private var focusedShadowOpacity: Double {
    palette.isLight ? CardMetrics.focusShadowOpacityLight : CardMetrics.focusShadowOpacity
  }

  private var framedShadowOpacity: Double {
    if isFocused && layout.usesFocusedShadow {
      return focusedShadowOpacity
    }
    return CardMetrics.restingShadowOpacity
  }

  private var framedShadowRadius: CGFloat {
    if isFocused && layout.usesFocusedShadow {
      return CardMetrics.focusShadowRadius
    }
    return CardMetrics.restingShadowRadius
  }

  private var framedShadowY: CGFloat {
    if isFocused && layout.usesFocusedShadow {
      return CardMetrics.focusShadowY
    }
    return CardMetrics.restingShadowY
  }

  @MainActor
  private func preparePreview() async {
    guard nativePreview == nil else { return }
    if let returning = cardPreviews?.takeReturningPreview(for: channel.channelKey) {
      nativePreview = returning
      return
    }
    do {
      // Skip transient focus stops, but overlap resolution with the end of the hover.
      try await Task.sleep(for: .seconds(1))
      async let remainingDelay: Void = Task.sleep(for: .seconds(1))
      let sourceURL = try await resolvePreviewURL(cachedURL: cachedPreviewURL, login: channel.login)
      try await remainingDelay
      try Task.checkCancellation()
      startPreviewPlayback(from: sourceURL)
    } catch {
      guard !Task.isCancelled else { return }
      Self.previewLogger.warning("Preview source resolution failed: \((error as NSError).domain) \((error as NSError).code)")
      cachedPreviewURL = nil
    }
  }

  private func resolvePreviewURL(cachedURL: URL?, login: String) async throws -> URL {
    if channel.platform == .twitch { ChatService.warmHistory(.twitch(login.lowercased())) }
    if let cachedURL {
      return cachedURL
    }
    if channel.platform == .kick {
      let source = try await KickPlaybackService.previewSource(for: login)
      try Task.checkCancellation()
      if let id = source.channelID { ChatService.warmHistory(.kick(id), kickSlug: login.lowercased()) }
      return source.url
    }
    return try await PlaybackService.previewHLSURL(for: login)
  }

  @MainActor
  private func startPreviewPlayback(from sourceURL: URL) {
    cachedPreviewURL = sourceURL
    let login = channel.login
    let platform = channel.platform
    let preview = NativeLivePreview()
    preview.start(url: sourceURL) { original in
      if platform == .kick {
        return try await KickPlaybackService.previewHLSURL(for: login, original: original)
      }
      return try await PlaybackService.pinnedHLSURL(for: login,
        targetBitrate: original ? 0 : 1_500_000, forceRefresh: true)
    }
    nativePreview = preview
  }

  @MainActor
  private func stopPreviewPlayback() {
    guard let nativePreview else { return }
    if cardPreviews?.opening?.preview !== nativePreview { nativePreview.stop() }
    self.nativePreview = nil
  }
}

extension EnvironmentValues {
  @Entry var previewAudioEnabled = false
  @Entry var cardPreviews: CardPreviewRegistry? = nil
  @Entry var streamPreviewsEnabled = true
}

private extension View {
  /// Attaches the channel card's press-and-hold context menu when at least one
  /// action is supplied. tvOS surfaces this on a long press of the focused card.
  @ViewBuilder
  func channelCardContextMenu(
    channel: FollowedChannel,
    onWatch: ((FollowedChannel) -> Void)?,
    onGoToChannel: ((FollowedChannel) -> Void)?,
    onNotInterested: ((FollowedChannel) -> Void)?,
    multiviewAvailable: Bool
  ) -> some View {
    if onWatch == nil && onGoToChannel == nil && onNotInterested == nil && !multiviewAvailable {
      self
    } else {
      contextMenu {
        if let onWatch {
          Button {
            onWatch(channel)
          } label: {
            Label("Watch", systemImage: "play.fill")
          }
        }
        if let onGoToChannel {
          Button {
            onGoToChannel(channel)
          } label: {
            Label("Go to Channel", systemImage: "person.crop.circle")
          }
        }
        if let onWatch {
          StreamCategoryLink(channel: channel, onWatch: onWatch)
        }
        MultiviewSelectionAction(channel: channel)
        if let onNotInterested {
          Button(role: .destructive) {
            onNotInterested(channel)
          } label: {
            Label("Not Interested", systemImage: "hand.thumbsdown")
          }
        }
      }
    }
  }
}

private extension View {
  /// Applies a fixed media aspect ratio only when a ratio is supplied. Passing
  /// `nil` leaves the view's existing (fixed-frame) sizing untouched — unlike
  /// `aspectRatio(nil, contentMode:)`, which would make the view adopt its
  /// content's intrinsic ratio (e.g. a 4:3 YouTube thumbnail) and overflow the
  /// 16:9 rail frame.
  @ViewBuilder
  func mediaAspectRatio(_ ratio: CGFloat?) -> some View {
    if let ratio {
      aspectRatio(ratio, contentMode: .fit)
    } else {
      self
    }
  }
}
