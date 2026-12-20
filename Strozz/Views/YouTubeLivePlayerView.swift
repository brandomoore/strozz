import AVKit
import SwiftUI

/// Full-screen native player for a YouTube-only live stream. Resolves the live
/// HLS manifest for the given video ID and plays it with the system `AVPlayer`
/// transport controls (so we get tvOS-native scrubbing, focus, and Now Playing
/// for free). Used for subscribed YouTube streamers who aren't on Twitch.
struct YouTubeLivePlayerView: View {
  let videoID: String
  let title: String?

  @Environment(\.dismiss) private var dismiss
  @State private var player: AVPlayer?
  @State private var errorMessage: String?
  @State private var isLoading = true
  @State private var resumeAfterBackground = false
  @State private var loadID: UUID? = UUID()

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()

      if let player {
        VideoPlayer(player: player)
          .ignoresSafeArea()
      } else if isLoading {
        VStack(spacing: 24) {
          ProgressView()
            .scaleEffect(1.6)
          Text(title ?? "Loading YouTube stream…")
            .font(.title3)
            .foregroundStyle(.white.opacity(0.85))
        }
      } else if let errorMessage {
        VStack(spacing: 28) {
          Icon(glyph: .brandYoutube, size: 64)
            .foregroundStyle(Color(red: 1, green: 0, blue: 0))
          Text(errorMessage)
            .font(.title3)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 900)
          Button("Close") { dismiss() }
            .buttonStyle(.bordered)
        }
        .padding(60)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
      // AVKit may already have paused the player by didEnterBackground.
      resumeAfterBackground = isLoading || player?.timeControlStatus == .playing
        || player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
    }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
      guard resumeAfterBackground || isLoading else { return }
      loadID = nil
      player?.pause()
      player = nil
      isLoading = true
    }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
      if loadID == nil { loadID = UUID() }
    }
    .task(id: loadID) {
      if let loadID { await loadStream(request: loadID) }
    }
    .onDisappear {
      player?.pause()
      player = nil
    }
  }

  private func loadStream(request: UUID) async {
    isLoading = true
    errorMessage = nil
    do {
      let url = try await YouTubeStreamResolver.hlsManifestURL(forVideoID: videoID)
      guard !Task.isCancelled, request == loadID else { return }
      let item = YouTubePlaybackPolicy.makeItem(url: url)
      let player = AVPlayer(playerItem: item)
      player.allowsExternalPlayback = true
      self.player = player
      player.play()
    } catch {
      guard !Task.isCancelled, request == loadID else { return }
      errorMessage =
        (error as? LocalizedError)?.errorDescription ?? "Couldn't load the YouTube stream."
    }
    isLoading = false
  }
}
