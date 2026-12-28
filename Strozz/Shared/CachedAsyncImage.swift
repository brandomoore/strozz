import OSLog
import SDWebImage
import SDWebImageSwiftUI
import SwiftUI

/// Best-effort cache prewarming, backed by SDWebImage's shared image cache. The
/// app uses SDWebImage for cacheable artwork (it already
/// powers chat emotes/badges and decodes WebP/animated content), so prewarming
/// here populates the *same* memory+disk cache that `CachedAsyncImage` and
/// `WebImage` read from — no second parallel cache. As tvOS recycles cards while
/// scrolling, an already-warmed thumbnail paints from cache instead of being
/// re-fetched and re-decoded.
final class ImageMemoryCache: @unchecked Sendable {
  static let shared = ImageMemoryCache()

  private init() {}

  /// Fetch `url` and store it in SDWebImage's cache ahead of time, so a view that
  /// later renders it (via `CachedAsyncImage`) paints on its first frame instead
  /// of popping in once the download finishes. Best-effort, low priority, and
  /// idempotent; a nil URL or an already-cached entry resolves immediately.
  func prewarm(_ url: URL?) async {
    guard let url else { return }
    await withCheckedContinuation { continuation in
      SDWebImageManager.shared.loadImage(
        with: url,
        options: [.lowPriority],
        progress: nil
      ) { _, _, _, _, _, _ in
        continuation.resume()
      }
    }
  }
}

/// Drop-in replacement for the two-closure `AsyncImage`, implemented as a thin
/// wrapper over SDWebImage's `WebImage`. Behavior matches `AsyncImage`:
/// `placeholder` shows until the image resolves, and a nil URL stays on the
/// placeholder. Routing through `WebImage` means media tiles, avatars, banners,
/// and static thumbnails share the single SDWebImage cache (memory + disk, WebP
/// aware) used everywhere else, so scrolling doesn't thrash the decoder and a
/// recycled card paints from cache on its first frame.
struct CachedAsyncImage<Content: View, Placeholder: View>: View {
  private let url: URL?
  private let content: (Image) -> Content
  private let placeholder: () -> Placeholder

  init(
    url: URL?,
    @ViewBuilder content: @escaping (Image) -> Content,
    @ViewBuilder placeholder: @escaping () -> Placeholder
  ) {
    self.url = url
    self.content = content
    self.placeholder = placeholder
  }

  var body: some View {
    // Pin animation off so cards/avatars render a single static frame, matching
    // the prior decoded-`UIImage` behavior; animated emotes have their own
    // `AnimatedImage`/`WebImage` paths in chat. SDWebImage serves an already
    // cached image synchronously, so a warmed tile still paints immediately.
    WebImage(url: url, isAnimating: .constant(false)) { image in
      content(image)
    } placeholder: {
      placeholder()
    }
  }
}

/// Twitch supports sizing and cache-busting in the URL. Kick requires its
/// original URL, so also bypass the local HTTP cache on each refresh.
enum LiveThumbnailPolicy {
  static func request(from url: URL, renderedWidth: CGFloat, scale: CGFloat) -> URLRequest {
    let fresh = freshURL(from: url, renderedWidth: renderedWidth, scale: scale, token: UUID().uuidString)
    return URLRequest(url: fresh ?? url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
  }

  static func load(_ request: URLRequest) async throws -> UIImage {
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
      let image = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
    return await image.byPreparingForDisplay() ?? image
  }

  /// Twitch live-preview size buckets (`{width}x{height}`), smallest first.
  static let sizeBuckets: [(width: Int, height: Int)] = [
    (320, 180), (480, 270), (640, 360),
  ]

  /// Smallest bucket whose pixel width covers the rendered card width, so a
  /// 6-across card fetches 320x180 while a 2-across card fetches 640x360.
  static func bucket(forRenderedWidth width: CGFloat, scale: CGFloat) -> (width: Int, height: Int) {
    let neededPixels = max(width, 1) * max(scale, 1)
    return sizeBuckets.first { CGFloat($0.width) >= neededPixels } ?? sizeBuckets[sizeBuckets.count - 1]
  }

  static func freshURL(from url: URL?, renderedWidth: CGFloat, scale: CGFloat, token: String) -> URL? {
    guard let url else { return nil }
    // Kick's thumbnail endpoint rejects extra query items with HTTP 400 and
    // supplies its own short cache lifetime.
    if url.host == "web.kick.com" { return url }
    let bucket = bucket(forRenderedWidth: renderedWidth, scale: scale)
    let sized = resizingTwitchPreview(url, to: bucket)
    return appendingCacheBust(sized, token: token)
  }

  /// Keep VOD/offline art cached, but give Twitch live loading posters a new
  /// URL on each load instead of replaying an old SDWebImage disk entry. Twitch's
  /// CDN can still serve a preview a few minutes behind the actual video.
  static func loadingPosterURL(from url: URL?, token: String) -> URL? {
    guard let url else { return nil }
    guard url.host == "static-cdn.jtvnw.net",
      url.path.hasPrefix("/previews-ttv/live_user_"),
      url.path.hasSuffix(".jpg") else { return url }
    return freshURL(from: url, renderedWidth: 640, scale: 1, token: token)
  }

  /// Rewrite the `-{width}x{height}.jpg` segment of a Twitch preview URL. Returns
  /// the URL unchanged when it doesn't match (e.g. a YouTube `hqdefault.jpg`,
  /// which has no resizable dimension segment).
  private static func resizingTwitchPreview(_ url: URL, to size: (width: Int, height: Int)) -> URL {
    let absolute = url.absoluteString
    guard let regex = try? NSRegularExpression(pattern: "-\\d+x\\d+(?=\\.jpg)") else { return url }
    let range = NSRange(absolute.startIndex..., in: absolute)
    guard regex.firstMatch(in: absolute, options: [], range: range) != nil else { return url }
    let replaced = regex.stringByReplacingMatches(
      in: absolute, options: [], range: range, withTemplate: "-\(size.width)x\(size.height)")
    return URL(string: replaced) ?? url
  }

  private static func appendingCacheBust(_ url: URL, token: String) -> URL {
    guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    var items = comps.queryItems ?? []
    items.append(URLQueryItem(name: "cb", value: token))
    comps.queryItems = items
    return comps.url ?? url
  }
}

extension EnvironmentValues {
  @Entry var liveThumbnailRefreshEnabled = true
  @Entry var liveThumbnailViewport: CGRect?
}

private struct ThumbnailRefresh: Equatable {
  let url: URL
  let bucketWidth: Int
  let revision: UUID?
}

/// Keep the previous picture visible while refreshing, without reloading the list.
struct LiveThumbnail<Content: View, Placeholder: View>: View {
  private let url: URL?
  private let isLive: Bool
  private let load: (URLRequest) async throws -> UIImage
  private let content: (Image) -> Content
  private let placeholder: () -> Placeholder

  @Environment(\.displayScale) private var displayScale
  @Environment(PlaybackReturnRefreshCoordinator.self) private var returnRefresh: PlaybackReturnRefreshCoordinator?
  @Environment(\.scenePhase) private var phase
  @Environment(\.liveThumbnailRefreshEnabled) private var refreshEnabled
  @Environment(\.liveThumbnailViewport) private var viewport
  @State private var visible = false
  @State private var picture: (url: URL, image: Image)?

  init(
    url: URL?,
    isLive: Bool = true,
    load: @escaping (URLRequest) async throws -> UIImage = LiveThumbnailPolicy.load,
    @ViewBuilder content: @escaping (Image) -> Content,
    @ViewBuilder placeholder: @escaping () -> Placeholder
  ) {
    self.url = url
    self.isLive = isLive
    self.load = load
    self.content = content
    self.placeholder = placeholder
  }

  var body: some View {
    if !isLive {
      CachedAsyncImage(url: url, content: content, placeholder: placeholder)
    } else {
      GeometryReader { geo in
        let bucket = LiveThumbnailPolicy.bucket(forRenderedWidth: geo.size.width, scale: displayScale)
        let refresh = url.flatMap { source in
          visible && refreshEnabled && phase == .active
            ? ThumbnailRefresh(url: source, bucketWidth: bucket.width, revision: returnRefresh?.thumbnailRevision)
            : nil
        }
        ZStack {
          if let picture, picture.url == url {
            content(picture.image)
          } else {
            placeholder()
          }
        }
        .frame(width: geo.size.width, height: geo.size.height)
        .clipped()
        .task(id: refresh) {
          guard let refresh else { return }
          while !Task.isCancelled {
            let request = LiveThumbnailPolicy.request(
              from: refresh.url, renderedWidth: CGFloat(refresh.bucketWidth), scale: 1)
            do {
              let image = try await load(request)
              guard !Task.isCancelled else { return }
              picture = (refresh.url, Image(uiImage: image))
            } catch {
              guard !Task.isCancelled else { return }
              Logger(subsystem: "com.thatcube.Strozz", category: "live-thumbnail")
                .debug("Preview refresh failed: \(error.localizedDescription, privacy: .private)")
            }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
          }
        }
      }
      .onScrollVisibilityChange(threshold: 0.01) {
        if viewport == nil { visible = $0 }
      }
      .onGeometryChange(for: Bool.self) { [viewport] proxy in
        // Home intentionally shows the next card past the scroll view's safe area.
        guard let viewport else { return false }
        return viewport.intersects(proxy.frame(in: .global))
      } action: { intersects in
        if viewport != nil { visible = intersects }
      }
    }
  }
}

#if canImport(UIKit)
  import UIKit
#endif

/// One-time bounds + memory-pressure handling for the shared SDWebImage cache.
///
/// Without this the cache is unbounded, which on a memory-constrained Apple TV
/// lets decoded thumbnails/avatars/emotes grow until the system jettisons the
/// app. `configure()` caps the in-memory and on-disk footprints and wires up
/// memory-warning / background notifications to flush the in-memory image cache
/// (the disk cache survives so warmed art still paints across launches).
enum ImageCacheConfigurator {
  /// ~96 MB of decoded images held in memory.
  private static let maxMemoryCost: UInt = 96 * 1024 * 1024
  /// ~256 MB of encoded images on disk.
  private static let maxDiskSize: UInt = 256 * 1024 * 1024
  /// Evict disk entries untouched for a week.
  private static let maxDiskAge: TimeInterval = 7 * 24 * 60 * 60

  @MainActor private static var didConfigure = false

  @MainActor
  static func configure() {
    guard !didConfigure else { return }
    didConfigure = true

    let config = SDImageCache.shared.config
    config.maxMemoryCost = maxMemoryCost
    config.maxDiskSize = maxDiskSize
    config.maxDiskAge = maxDiskAge

    #if canImport(UIKit)
      let center = NotificationCenter.default
      center.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification,
        object: nil, queue: .main
      ) { _ in
        SDImageCache.shared.clearMemory()
      }
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil, queue: .main
      ) { _ in
        SDImageCache.shared.clearMemory()
      }
    #endif
  }
}
