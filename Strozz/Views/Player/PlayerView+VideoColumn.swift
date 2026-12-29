import AVKit
import GameController
import Observation
import SwiftUI
import UIKit

extension PlayerView {
  /// The concurrent YouTube viewer count to show in the player's per-platform
  /// row, or `nil` when this stream's creator isn't live on YouTube. Primary
  /// source is the live "watching now" count captured for free from the same
  /// YouTube watch page the alt-source resolver already fetches for this stream —
  /// so it reflects the actually-playing source for simulcasters and costs no
  /// extra request and no metered YouTube Data API call. Falls back to the public
  /// snapshot the Home cards use (keyed by the streamer's YouTube channel ID from
  /// followed-channel enrichment or the Twitch→YouTube alias table) when the live
  /// resolve hasn't produced a count yet. For streamers missing from the shared
  /// alias snapshot, the merged live chat can supply the count from its already
  /// fetched watch page. Only live sources contribute a count.
  var youtubeViewerCountForCurrentStream: Int? {
    guard !isVOD, model.primaryPlatform == .twitch else { return nil }
    if let live = youtubeViewerCount { return live }
    if let merged = chat.youtubeConcurrentViewers { return merged }

    let login = activeChannel.isEmpty ? channel : activeChannel
    guard !login.isEmpty else { return nil }

    return environment.cardViewers.youtubeCount(forTwitchLogin: login)
  }

  var videoColumn: some View {
    singlePlayerTransportHandler(videoColumnContent)
  }

  @ViewBuilder
  private var playerVideoSurface: some View {
    // The launch control is constant across grid/expanded layouts.
    if usesDirectMultiviewVideoLayer() {
      PreviewVideoSurface(player: player)
    } else {
      VideoSurface(player: player, openingPreview: openingPreview)
    }
  }

  private var loadingSurface: some View {
    StreamLoadingView(
      posterURL: model.livePlatform == .kick ? nil : posterURL,
      avatarURL: channelAvatarURL,
      title: isVOD ? activeVOD?.title : offlineDisplayName,
      isLoading: isLoading
    )
    .padding(.trailing, isMultiviewCompact ? 0 : loadingChatInset)
    .opacity(model.presentationState == .loading ? 1 : 0)
    .allowsHitTesting(false)
    .accessibilityHidden(model.presentationState != .loading)
    .animation(nil, value: isLoading)
  }

  private var videoColumnContent: some View {
    ZStack(alignment: .bottom) {
      playerVideoSurface
        .id(ObjectIdentifier(player))
        .accessibilityIdentifier("player-video-surface")
        .accessibilityLabel(isVOD ? "Recorded video" : "\(currentLiveTarget.platform.title) stream")
        .accessibilityValue(isLoading ? "Loading" : "Ready")
        // Shared loading surface: the stream's frame behind the channel's
        // avatar, name, and a native spinner. Anchored as an overlay on the
        // video so it tracks the *exact* video frame in every chat layout — the
        // shrunken column in side mode, full-bleed in overlay/glass — instead of
        // escaping to fullscreen. Reveal video as soon as native playback
        // starts; fading this cover would hide video that's already audible.
        .overlay {
          if let opening = openingPreview, !opening.finished, opening.preview.isReady,
            !isOffline, errorMessage == nil, !isUsingAltSource, !isAudioOnlyActive,
            !isUserPaused, backgroundedAt == nil,
            activeChannel.isEmpty || activeChannel.lowercased() == channel.lowercased() {
            ExpandingPreview(opening: opening, reduceMotion: reduceMotion)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
              .task {
                defer { opening.finish() }
                while !opening.finished {
                  if !model.isLoading, opening.destination?.isReadyForDisplay == true {
                    do { try await opening.handOver(to: model) } catch { return }
                    return
                  }
                  if opening.preview.player.timeControlStatus != .playing { return }
                  do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                }
              }
              .onDisappear { opening.finish() }
          } else {
            loadingSurface
              .onAppear { openingPreview?.finish() }
          }
        }
        .task(id: model.presentationState == .ready && openingPreview?.finished != false) {
          guard model.presentationState == .ready, openingPreview?.finished != false else { return }
          await model.fadeInOpeningAudio(milliseconds: 320)
        }

      if isAudioOnlyActive, !isLoading, errorMessage == nil, !isOffline {
        AudioVisualizerContainer(
          monitor: audioLevelMonitor,
          avatarURL: channelAvatarURL,
          palette: palette
        )
        .transition(.opacity)
        .onAppear {
          audioLevelMonitor.start(
            audioPlaylistURL: audioOnlyPlaylistURL,
            headers: livePlaybackHeaders,
            currentDate: { [weak model] in model?.player.currentItem?.currentDate() }
          )
        }
        .onDisappear { audioLevelMonitor.stop() }
      }

      if captionsEnabled, !isMultiviewCompact, !isVOD, errorMessage == nil, !isOffline {
        CaptionOverlayView(
          controller: captionController,
          controlsVisible: showControls,
          fontScale: captionsFontScale,
          verticalPosition: captionsVerticalPosition,
          backgroundStyle: CaptionBackgroundStyle.from(captionsBackgroundStyleRaw),
          outline: captionsOutline,
          shadow: captionsShadow,
          fontWeight: CaptionFontWeight.from(captionsFontWeightRaw).weight,
          textColor: CaptionTextColor.from(captionsTextColorRaw).color,
          textOpacity: captionsTextOpacity
        )
        .transition(.opacity)
      }

      if showControls, !isMultiviewCompact, model.presentationState == .ready {
        VStack {
          HStack(alignment: .top) {
            PlayerTitleHeader(
              title: streamTitle.isEmpty ? channelDisplayName : streamTitle,
              latency: latencyReadout,
              hermes: hermes,
              chat: chat,
              youtubeViewerCount: youtubeViewerCountForCurrentStream,
              showSubheader: !isVOD,
              showLatency: showLatencyBadge,
              showViewerCount: showViewerCount,
              streamStartedAt: showStreamDuration && !isUsingAltSource ? model.channelStreamStartedAt : nil,
              creatorViewerCounts: model.creatorSession.viewerCounts
            )
            Spacer(minLength: 24)
            if let remaining = sleepRemainingSeconds {
              SleepCountdownBadge(text: SleepCountdownBadge.format(seconds: remaining))
            } else if sleepUntilStreamEnds {
              SleepCountdownBadge(text: "End of stream")
            }
          }
          if showLatencyDiagnostics {
            HStack {
              DiagnosticsPanel(lines: diagnosticsLines, events: diagEvents)
              Spacer()
            }
            .padding(.top, 12)
          }
          Spacer()
        }
        .padding(.top, 36)
        .padding(.leading, 40)
        .padding(.trailing, controlsTrailingInset)
        .background(
          LinearGradient(
            stops: [
              .init(color: .black.opacity(1.0), location: 0.0),
              .init(color: .black.opacity(0.72), location: 0.44),
              .init(color: .clear, location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
          )
          .frame(maxWidth: .infinity)
          .frame(height: 280)
          .allowsHitTesting(false),
          alignment: .top
        )
      }

      // Only expose the video focus target while controls are hidden.
      // Otherwise, left-edge movement from the control cluster can escape
      // into this invisible target and appear as lost focus.
      if !showControls, !isOffline, errorMessage == nil, !isMultiviewCompact {
        Color.clear
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .contentShape(Rectangle())
          .focusable()
          .focused($focus, equals: .video)
          .accessibilityIdentifier("player-video-focus")
          .accessibilityLabel("Player controls")
          .onTapGesture { revealControls(preferredFocus: .quality) }
      }

      if isOffline && !isMultiviewCompact {
        offlineState
      } else if let errorMessage, !isMultiviewCompact {
        VStack(spacing: 24) {
          if model.audioInterrupted {
            Text("Playback interrupted").font(.title2).bold()
          } else {
            Text("Couldn't play \(activeChannel)").font(.title2).bold()
          }
          Text(errorMessage)
            .foregroundStyle(.secondary)
          if model.audioInterrupted {
            Button("Resume playback") { resumeAfterAudioInterruption() }
              .focused($focus, equals: .audioResume)
          } else if isNativeLiveVideo {
            Button("Try Again") {
              prepareNativeLiveResume()
              resetDiagnostics()
              Task { await load(reason: "native user retry") }
            }
            .focused($focus, equals: .nativeRetry)
            .accessibilityIdentifier("native-playback-retry")
          } else if isUsingAltSource {
            Button("Try Again") {
              self.errorMessage = nil
              Task { await switchToAltYouTubeSource() }
            }
            .focused($focus, equals: .nativeRetry)
          }
          Button("Back") { closePlayer() }
            .focused($focus, equals: .errorBack)
        }
        .padding(40)
        .foregroundStyle(glassDisabled ? palette.chromeOnOpaque : .primary)
        .background {
          if glassDisabled { RoundedRectangle(cornerRadius: 24).fill(palette.chromeOpaqueSurface) }
          else { RoundedRectangle(cornerRadius: 24).fill(.regularMaterial) }
        }
        .defaultFocus($focus, model.audioInterrupted ? .audioResume
          : (isNativeLiveVideo || isUsingAltSource ? .nativeRetry : .errorBack))
      } else if showControls && !isMultiviewCompact {
        bottomOverlay
      }
    }
    .onChange(of: model.multiviewContext?.playPauseRequests) { _, _ in handlePlayerPlayPauseCommand() }
  }

  @ViewBuilder
  private func singlePlayerTransportHandler(_ content: some View) -> some View {
    if model.multiviewContext == nil {
      content.onPlayPauseCommand { handlePlayerPlayPauseCommand() }
    } else {
      content
    }
  }

  func handlePlayerPlayPauseCommand() {
    if !isMultiviewCompact, model.audioInterrupted {
      isUserPaused = false
      resumeAfterAudioInterruption()
      return
    }
    guard !isMultiviewCompact, rewindAvailable, errorMessage == nil, !isOffline, !isLoading else { return }
    toggleRewindPlayPause()
  }

  // MARK: - Offline empty state

  var offlineDisplayName: String {
    channelDisplayName.isEmpty ? activeChannel : channelDisplayName
  }

  /// Horizontal shift applied to the offline empty-state content so it stays
  /// visually centered in the *uncovered* area. In overlay/glass chat modes the
  /// video (and this empty state) spans the full screen while the chat pane
  /// floats over the right edge, so without this the content reads as
  /// off-center. Shift left by half the width the chat occupies. The chat width
  /// is user-customizable, so this tracks `chatWidth`.
  var offlineContentHorizontalOffset: CGFloat {
    guard showChat, chatLayoutMode.isOverlay else { return 0 }
    switch chatLayoutMode {
    case .glass:
      return -(chatWidth + GlassChatPaneStyle.edgeInset) / 2
    case .overlay:
      return -chatWidth / 2
    case .side:
      return 0
    }
  }

  var offlineState: some View {
    ZStack {
      // Opaque backdrop so the frozen last frame never bleeds through.
      palette.playerBackdrop.ignoresSafeArea()

      VStack(spacing: 28) {
        offlineAvatar

        VStack(spacing: 10) {
          Text("OFFLINE")
            .font(.caption.weight(.bold))
            .tracking(2.5)
            .foregroundStyle(.white.opacity(0.55))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.white.opacity(0.10), in: Capsule())

          Text(offlineDisplayName)
            .font(.system(size: 46, weight: .bold))
            .foregroundStyle(.white)

          Text("The stream has ended.")
            .font(.title3)
            .foregroundStyle(.white.opacity(0.6))

          Text("Catch up on recent videos and clips, or check back soon.")
            .font(.body)
            .foregroundStyle(.white.opacity(0.45))
            .multilineTextAlignment(.center)
        }

        Button {
          presentChannelPage()
        } label: {
          Label("View Channel", systemImage: "play.rectangle.on.rectangle")
            .font(.headline)
            .padding(.horizontal, 10)
        }
        .buttonStyle(.borderedProminent)
        .tint(ThemePalette.brandPurple)
        .focused($focus, equals: .offlineViewChannel)
        .onMoveCommand { direction in
          if direction == .right && showChat { focus = chatFocusAnchor }
        }
        .padding(.top, 8)
      }
      .frame(maxWidth: 760)
      .padding(48)
      .offset(x: offlineContentHorizontalOffset)
      .animation(.easeOut(duration: 0.18), value: offlineContentHorizontalOffset)
    }
    .transition(.opacity)
  }

  @ViewBuilder
  var offlineAvatar: some View {
    Group {
      if let channelAvatarURL {
        CachedAsyncImage(url: channelAvatarURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          offlineAvatarPlaceholder
        }
      } else {
        offlineAvatarPlaceholder
      }
    }
    .frame(width: 132, height: 132)
    .clipShape(Circle())
    .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
    .grayscale(0.6)
    .opacity(0.9)
  }

  var offlineAvatarPlaceholder: some View {
    ZStack {
      Circle().fill(.white.opacity(0.10))
      Icon(glyph: .userCircle, size: 64)
        .foregroundStyle(.white.opacity(0.7))
    }
  }

}
