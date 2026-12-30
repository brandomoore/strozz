import OSLog
import SwiftUI

@MainActor
final class MobileThumbnailCache {
  static let shared = MobileThumbnailCache()

  private final class Entry {
    let image: UIImage
    let revision: UUID?
    let expires = ContinuousClock.now.advanced(by: .seconds(30))

    init(_ image: UIImage, revision: UUID?) {
      self.image = image
      self.revision = revision
    }
  }

  private let images = NSCache<NSURL, Entry>()
  private var pending: [URL: (revision: UUID?, task: Task<UIImage?, Never>)] = [:]
  private let load: (URLRequest) async throws -> UIImage

  init(load: @escaping (URLRequest) async throws -> UIImage = LiveThumbnailPolicy.load) {
    self.load = load
    images.totalCostLimit = 24 * 1024 * 1024
    images.countLimit = 32
  }

  func image(for url: URL?) -> UIImage? {
    guard let url else { return nil }
    return images.object(forKey: url as NSURL)?.image
  }

  private func freshImage(_ url: URL, revision: UUID?) -> UIImage? {
    if let entry = images.object(forKey: url as NSURL), entry.revision == revision,
      entry.expires > .now { return entry.image }
    return nil
  }

  func fetch(_ url: URL, revision: UUID?) async -> UIImage? {
    if let image = freshImage(url, revision: revision) { return image }
    return await start(url, revision: revision, priority: .userInitiated).value
  }

  func prefetch(_ url: URL, revision: UUID?) {
    guard pending.count < 6, pending[url] == nil, freshImage(url, revision: revision) == nil else { return }
    _ = start(url, revision: revision, priority: .utility)
  }

  private func start(_ url: URL, revision: UUID?, priority: TaskPriority) -> Task<UIImage?, Never> {
    if let current = pending[url] {
      if current.revision == revision { return current.task }
      current.task.cancel()
    }
    let task = Task(priority: priority) { () -> UIImage? in
      defer { if !Task.isCancelled { pending[url] = nil } }
      do {
        let request = LiveThumbnailPolicy.request(from: url, renderedWidth: 640, scale: 1)
        let image = try await load(request)
        guard !Task.isCancelled else { return nil }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        images.setObject(Entry(image, revision: revision), forKey: url as NSURL, cost: cost)
        return image
      } catch {
        Logger(subsystem: "com.thatcube.Strozz", category: "live-thumbnail")
          .debug("Preview refresh failed: \(error.localizedDescription, privacy: .private)")
        return nil
      }
    }
    pending[url] = (revision, task)
    return task
  }
}

struct MobileStreamThumbnail: View {
  private struct Refresh: Equatable {
    let revision: UUID?
  }

  let url: URL?
  let isLive: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var phase
  @Environment(\.liveThumbnailRefreshEnabled) private var enabled
  @Environment(PlaybackReturnRefreshCoordinator.self) private var refresh: PlaybackReturnRefreshCoordinator?
  @State private var visible = false
  @State private var picture: UIImage?

  var body: some View {
    if isLive, let url {
      let request = visible && enabled && phase == .active ? Refresh(revision: refresh?.thumbnailRevision) : nil
      ZStack {
        if let image = picture ?? MobileThumbnailCache.shared.image(for: url) {
          Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            .contentTransition(.opacity)
        } else {
          placeholder
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
      .task(id: request) {
        guard let request else { return }
        while !Task.isCancelled {
          if let image = await MobileThumbnailCache.shared.fetch(url, revision: request.revision) {
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { picture = image }
          }
          do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
      }
    } else {
      CachedAsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { placeholder }
    }
  }

  private var placeholder: some View {
    Icon(glyph: .broadcast, size: 28).foregroundStyle(.secondary)
  }
}

struct MobileStreamButton<Label: View>: View {
  let channel: FollowedChannel
  let channels: [FollowedChannel]
  let onSelect: (FollowedChannel) -> Void
  @ViewBuilder let label: () -> Label
  @Environment(\.mobileOpeningSource) private var source
  @Environment(\.scenePhase) private var phase
  @Environment(\.liveThumbnailRefreshEnabled) private var enabled
  @Environment(PlaybackReturnRefreshCoordinator.self) private var refresh: PlaybackReturnRefreshCoordinator?
  @State private var bounds = MobileOpeningSource()
  @State private var visible = false

  var body: some View {
    Button {
      source?.frame = bounds.frame
      onSelect(channel)
    } label: {
      label().environment(\.mobileArtworkBounds, bounds)
    }
    .buttonStyle(.plain)
    .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
    .task(id: visible && enabled && phase == .active) {
      guard visible, enabled, phase == .active, channel.isLive, !channels.isEmpty,
        let index = channels.firstIndex(where: { $0.channelKey == channel.channelKey }) else { return }
      let revision = refresh?.thumbnailRevision
      for distance in 1...4 {
        for neighbor in [index + distance, index - distance] where channels.indices.contains(neighbor) {
          let next = channels[neighbor]
          if next.isLive, let url = next.thumbnailURL {
            MobileThumbnailCache.shared.prefetch(url, revision: revision)
          }
        }
      }
    }
  }
}

@MainActor
final class MobileOpeningSource {
  var frame: CGRect?
}

extension EnvironmentValues {
  @Entry var mobileOpeningSource: MobileOpeningSource?
  @Entry var mobileArtworkBounds: MobileOpeningSource?
}
