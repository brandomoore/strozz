import SwiftUI

/// Resolves the *live concurrent viewer* count ("watching now") for a YouTube
/// live broadcast from its public watch page, so a dual-platform streamer's Home
/// card can sum YouTube viewers even when the shared `youtube-live.json` snapshot
/// shipped a `null` viewer count (the official `videos.list` endpoint the CI
/// generator uses frequently omits `liveStreamingDetails.concurrentViewers`).
///
/// **Why scrape, and why anonymous:** YouTube's official concurrent-viewer field
/// is unreliable and per-project quota-bound, so it can't be polled per device.
/// The public watch page exposes the same number the web player shows in
/// `ytInitialData` as `"originalViewCount"`, gated by `"isLiveNow":true`. The
/// request is parameter-free and anonymous — no API key, no per-user OAuth, no
/// viewer data uploaded — so it preserves the app's "Data Not Collected" posture
/// and scales to any number of users (mirroring the existing anonymous watch-page
/// routes in `AltSourceService`/`ChatService+YouTube`).
///
/// Visible cards share bounded, throttled lookups. A confirmed channel link
/// can be checked even when the public live catalog doesn't cover that creator.
@MainActor
@Observable
final class YouTubeConcurrentViewersService {
  enum Target: Hashable, Sendable {
    case video(String), channel(String)
    case candidates(login: String, ids: [String])
    case profile(LivePlatform, String)
  }

  struct Broadcast: Sendable { let viewers: Int? }

  private let aliases = TwitchYouTubeAliasService.shared
  private let live = YouTubeLiveSnapshotService()
  private let kick: KickDiscoveryService
  private let fetch: @Sendable (Target) async -> Broadcast?
  private var broadcasts: [Target: Broadcast] = [:]
  @ObservationIgnored private var lastFetched: [Target: Date] = [:]
  @ObservationIgnored private var observers: [Target: Int] = [:]
  @ObservationIgnored private var requests: [Target: Task<Void, Never>] = [:]
  private static let maxConcurrency = 6
  private static let minRefreshInterval: TimeInterval = 90
  private nonisolated static let userAgent =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36"

  init(kick: KickDiscoveryService, fetch: @escaping @Sendable (Target) async -> Broadcast? = lookup) {
    self.kick = kick
    self.fetch = fetch
  }

  func refreshCatalogWhileActive() async {
    while !Task.isCancelled {
      async let aliasesReady: Void = aliases.refreshIfNeeded()
      async let snapshotReady: Void = live.refreshIfNeeded()
      async let directoryReady: Void = aliases.refreshDirectory()
      _ = await (aliasesReady, snapshotReady, directoryReady)
      do { try await Task.sleep(for: .seconds(120)) } catch { return }
    }
  }

  static func discoverChannel(login: String, excluding current: String?) async -> String? {
    let aliases = TwitchYouTubeAliasService.shared
    let login = login.lowercased()
    if let recent = aliases.recentlyVerifiedChannel(for: login), recent != current { return recent }
    await aliases.refreshDirectory()
    guard let ids = aliases.candidates[login], ids.count <= 4 else { return nil }
    return await verifiedBroadcast(login: login, ids: ids.filter { $0 != current })?.channel
  }

  private nonisolated static func verifiedBroadcast(login: String, ids: [String]) async
    -> (channel: String, id: String, viewers: Int?)? {
    var match: (channel: String, id: String, viewers: Int?)?
    for id in ids {
      guard !Task.isCancelled else { return nil }
      guard let live = try? await AltSourceService.resolveLiveBroadcast(from: id, requiringTwitch: login) else { continue }
      guard match == nil else { return nil }
      match = (id, live.id, live.viewers)
    }
    if let match, !Task.isCancelled {
      await TwitchYouTubeAliasService.shared.rememberLiveChannel(match.channel, for: login)
    }
    return match
  }

  nonisolated static func directory(_ data: Data) async throws -> [String: [String]] {
    struct Directory: Decodable {
      struct Entry: Decodable { let login: String; let ids: [String] }
      let youtube: [Entry]
    }
    let rows = try JSONDecoder().decode(Directory.self, from: data).youtube
    var result: [String: [String]] = [:]
    var owners = Set<String>()
    for row in rows {
      guard result[row.login] == nil, !row.ids.isEmpty else { throw URLError(.cannotParseResponse) }
      for id in row.ids {
        guard id.wholeMatch(of: /UC[A-Za-z0-9_-]{22}/) != nil, owners.insert(id).inserted else {
          throw URLError(.cannotParseResponse)
        }
      }
      result[row.login] = row.ids
    }
    return result
  }

  private func source(for channel: FollowedChannel) -> (lookup: Target?, known: Int?, live: Bool) {
    guard channel.isLive else { return (nil, nil, false) }
    let root = PlatformLiveTarget(platform: channel.platform, channel: channel.login)
    if channel.platform != .youtube, let saved = CreatorLiveSession.SavedLinks.current.sources(for: root) {
      return source(linked: saved.youtube, attached: nil)
    }
    let linked: String?
    switch channel.platform {
    case .twitch:
      linked = twitchTarget(channel.login) ?? channel.youtubeTarget ?? channel.kick?.youtubeTarget
      if linked == nil, channel.youtube == nil, let ids = aliases.candidates[channel.channelKey], ids.count <= 4 {
        return (.candidates(login: channel.channelKey, ids: ids), nil, false)
      }
    case .kick:
      let owner = CreatorSourceResolver.uniqueKey(for: channel.login, in: kick.links)
      linked = owner.flatMap(twitchTarget) ?? channel.youtubeTarget ?? kick.youtubeTargets[channel.channelKey]
    case .youtube: linked = channel.login
    }
    if channel.platform == .youtube, let count = channel.viewerCount { return (nil, count, true) }
    if linked == nil, channel.youtube == nil {
      return (.profile(channel.platform, channel.login.lowercased()), nil, false)
    }
    return source(linked: linked, attached: channel.youtube)
  }

  private func twitchTarget(_ login: String) -> String? {
    aliases.youtubeChannelID(forTwitchLogin: login) ?? kick.youtubeTargets[login.lowercased()]
  }

  private func source(linked: String?, attached: YouTubePresence?) -> (lookup: Target?, known: Int?, live: Bool) {
    let presence = (attached?.channelID ?? linked).flatMap(live.presence(forChannelID:)) ?? attached
    if let presence, presence.isLive {
      if let number = presence.viewerCount { return (nil, number, true) }
      if let video = presence.videoID { return (.video(video), nil, true) }
    }
    return (linked.flatMap(CreatorSourceResolver.youtubeTarget).map(Target.channel), nil, presence?.isLive == true)
  }

  func target(for channel: FollowedChannel) -> Target? { source(for: channel).lookup }

  func hasYouTubeSimulcast(_ channel: FollowedChannel) -> Bool {
    guard channel.platform != .youtube else { return false }
    let source = source(for: channel)
    return source.live || source.lookup.flatMap { broadcasts[$0] } != nil
  }

  func youtubeCount(forTwitchLogin login: String) -> Int? {
    let source = source(linked: twitchTarget(login), attached: nil)
    return source.known ?? source.lookup.flatMap { broadcasts[$0]?.viewers }
  }

  func total(for channel: FollowedChannel) -> Int? {
    let source = source(for: channel)
    guard let youtube = source.known ?? source.lookup.flatMap({ broadcasts[$0]?.viewers }) else { return channel.combinedViewerCount }
    return youtube + channel.livePlatformViewerCounts.filter { $0.platform != .youtube }.reduce(0) { $0 + $1.count }
  }

  func observe(_ target: Target) async {
    observers[target, default: 0] += 1
    defer {
      observers[target, default: 1] -= 1
      if observers[target] == 0 {
        observers[target] = nil
        requests[target]?.cancel()
      }
    }
    while !Task.isCancelled {
      scheduleVisible()
      do { try await Task.sleep(for: .seconds(Self.minRefreshInterval)) } catch { return }
    }
  }

  private func scheduleVisible() {
    let cutoff = Date().addingTimeInterval(-Self.minRefreshInterval)
    for (target, date) in lastFetched where date < cutoff && observers[target] == nil {
      lastFetched[target] = nil
      broadcasts[target] = nil
    }
    for target in observers.keys where requests[target] == nil && (lastFetched[target] ?? .distantPast) <= cutoff {
      guard requests.count < Self.maxConcurrency else { break }
      if case .profile = target, broadcasts[target] == nil, let last = lastFetched[target],
         Date().timeIntervalSince(last) < 900 { continue }
      requests[target] = Task(priority: .utility) {
        let value = await fetch(target)
        if !Task.isCancelled {
          lastFetched[target] = Date()
          broadcasts[target] = value
        }
        requests[target] = nil
        scheduleVisible()
      }
    }
  }

  private nonisolated static func lookup(_ target: Target) async -> Broadcast? {
    switch target {
    case .video(let id): return await fetchConcurrentViewers(videoID: id).map { Broadcast(viewers: $0) }
    case .channel(let channel): return try? await Broadcast(viewers: channelViewers(channel))
    case .profile(let platform, let login):
      let root = PlatformLiveTarget(platform: platform, channel: login)
      guard let channel = try? await CreatorSourceResolver.resolve(root).youtube, !Task.isCancelled else { return nil }
      return try? await Broadcast(viewers: channelViewers(channel))
    case .candidates(let login, let ids):
      guard let match = await verifiedBroadcast(login: login, ids: ids) else { return nil }
      if let viewers = match.viewers { return Broadcast(viewers: viewers) }
      return Broadcast(viewers: await fetchConcurrentViewers(videoID: match.id))
    }
  }

  nonisolated static func channelViewers(_ channel: String) async throws -> Int? {
    let broadcast = try await AltSourceService.resolveLiveBroadcast(from: channel)
    try Task.checkCancellation()
    if let viewers = broadcast.viewers { return viewers }
    return await fetchConcurrentViewers(videoID: broadcast.id)
  }

  // MARK: - Watch-page scrape

  /// Fetches the public watch page for `videoID` and returns its concurrent
  /// viewer count, but only when the page reports the broadcast is live now —
  /// otherwise `originalViewCount` would be a *total* view count, not viewers.
  nonisolated static func fetchConcurrentViewers(videoID: String) async -> Int? {
    guard let url = URL(string: "https://www.youtube.com/watch?v=\(videoID)") else { return nil }
    var request = URLRequest(url: url)
    request.timeoutInterval = 12
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
    request.setValue("YES+1", forHTTPHeaderField: "Cookie")

    guard let (data, response) = try? await NetworkClient.api.data(for: request),
      let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode)
    else { return nil }

    let html = String(decoding: data, as: UTF8.self)
    return concurrentViewers(inWatchHTML: html)
  }

  /// Also used by the merged-chat bootstrap, which already fetches this same
  /// live watch page even for streamers absent from the shared alias snapshot.
  nonisolated static func concurrentViewers(inWatchHTML html: String) -> Int? {
    guard firstMatch(in: html, pattern: "\"isLiveNow\":true") != nil else { return nil }
    return liveViewerCount(in: html)
  }

  /// Only after the player has confirmed a live broadcast, never a VOD.
  nonisolated static func liveViewerCount(in html: String) -> Int? {
    if let raw = firstMatch(in: html, pattern: "\"originalViewCount\":\"([0-9]+)\""),
      let value = Int(raw) {
      return value
    }

    // Fallback: the localized "N watching now" run if the machine field moves.
    if let raw = firstMatch(
      in: html, pattern: "\"runs\":\\[\\{\"text\":\"([0-9,]+)\"\\},\\{\"text\":\" watching now\""),
      let value = Int(raw.replacingOccurrences(of: ",", with: "")) {
      return value
    }
    return nil
  }

  /// Returns the first capture group of `pattern` in `text`, or the whole match
  /// when the pattern has no capture group.
  nonisolated private static func firstMatch(in text: String, pattern: String) -> String? {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let range = NSRange(text.startIndex..., in: text)
    guard let match = regex.firstMatch(in: text, range: range) else { return nil }
    let group = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
    guard let resolved = Range(group, in: text) else { return nil }
    return String(text[resolved])
  }
}

extension View {
  func observingCardViewers(for channel: FollowedChannel) -> some View {
    modifier(CardViewerObservation(channel: channel))
  }
}

private struct CardViewerObservation: ViewModifier {
  let channel: FollowedChannel
  @Environment(YouTubeConcurrentViewersService.self) private var viewers: YouTubeConcurrentViewersService?
  @Environment(\.scenePhase) private var phase

  func body(content: Content) -> some View {
    let target = phase == .active ? viewers?.target(for: channel) : nil
    content.task(id: target, priority: .utility) {
      if let target { await viewers?.observe(target) }
    }
  }
}
