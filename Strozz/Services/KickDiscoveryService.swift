import Foundation
import Observation
import OSLog

enum KickUnifiedFeed {
  static func sortedByViewers(_ channels: [FollowedChannel],
                              total: (FollowedChannel) -> Int? = { $0.combinedViewerCount }) -> [FollowedChannel] {
    let counts = channels.map { total($0) ?? 0 }
    return channels.indices.sorted {
      counts[$0] == counts[$1] ? channels[$0].channelKey < channels[$1].channelKey : counts[$0] > counts[$1]
    }.map { channels[$0] }
  }

  static func preservingOrder(of original: [FollowedChannel], merged: [FollowedChannel],
                              links: [String: String]) -> [FollowedChannel] {
    let order = Dictionary(original.enumerated().map { ($0.element.channelKey, $0.offset) },
                           uniquingKeysWith: min)
    let identities = Identities(links)
    return merged.indices.map { index in
      let position = identities.keys(for: merged[index]).compactMap { order[$0] }.min() ?? Int.max
      return (index: index, position: position)
    }.sorted {
      $0.position == $1.position
        ? merged[$0.index].channelKey < merged[$1.index].channelKey : $0.position < $1.position
    }.map { merged[$0.index] }
  }

  struct Identities {
    private let links: [String: String]
    private let uniqueOwners: [String: String]

    init(_ links: [String: String]) {
      self.links = links
      uniqueOwners = Dictionary(grouping: links, by: \.value).compactMapValues {
        $0.count == 1 ? $0.first?.key : nil
      }
    }

    func keys(for channel: FollowedChannel) -> Set<String> {
      var keys: Set<String> = [channel.channelKey]
      let slug = channel.platform == .kick ? channel.login.lowercased()
        : channel.kick?.slug ?? links[channel.login.lowercased()]
      if let slug, let owner = uniqueOwners[slug] {
        keys.formUnion([owner, "kick:\(slug)"])
      }
      return keys
    }
  }

  @MainActor
  static func confirmedLinks(for twitch: [FollowedChannel]) -> [String: String] {
    var links = KickAliasService().aliases
    let savedLinks = CreatorLiveSession.SavedLinks()
    for channel in twitch where channel.platform != .youtube {
      let login = channel.login.lowercased()
      if let saved = savedLinks.sources(for: .init(platform: channel.platform, channel: login)),
         let owner = saved.twitch {
        links[owner] = saved.kick
      }
    }
    return links
  }

  static func mergeDirectory(twitch: [FollowedChannel], kick: [FollowedChannel],
                             links: [String: String]) -> [FollowedChannel] {
    let sources = kick.map(kickSource(from:))
    let merged = merge(twitch: twitch, kick: sources, links: links)
    let standalone = Set(merged.filter { $0.platform == .kick }.map(\.channelKey))
    // Keep the original directory rows, including maturity flags and artwork.
    return interleave(merged.filter { $0.platform == .twitch },
                      kick.filter { standalone.contains($0.channelKey) })
  }

  /// Links are explicit creator identities, never a match on display name.
  static func merge(twitch: [FollowedChannel], kick: [KickChannel], links: [String: String]) -> [FollowedChannel] {
    let sources = kick + twitch.filter { $0.platform == .kick }.map(kickSource(from:))
    let bySlug = Dictionary(sources.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
    let owners = Dictionary(grouping: links, by: \.value)
    var consumed = Set<String>()
    var result = twitch.map { channel in
      guard channel.platform == .twitch, let slug = links[channel.login.lowercased()],
        owners[slug]?.count == 1,
        let linked = bySlug[slug], consumed.insert(slug).inserted else { return channel }
      if !channel.isLive, linked.isLive {
        var promoted = linked.followedChannel
        promoted.youtube = channel.youtube
        return promoted
      }
      var merged = channel
      merged.kick = linked
      return merged
    }
    let linked = Set(result.filter { $0.platform == .twitch }.compactMap { $0.kick?.slug })
      .intersection(consumed)
    result.removeAll { $0.platform == .kick && linked.contains($0.login.lowercased()) }
    result += sources.filter { !consumed.contains($0.slug) }.map(\.followedChannel)
    var seen = Set<String>()
    return result.filter { seen.insert($0.channelKey).inserted }
  }

  private static func kickSource(from channel: FollowedChannel) -> KickChannel {
    var source = KickChannel(slug: channel.login.lowercased(), displayName: channel.displayName,
      title: channel.title, category: channel.gameName, viewerCount: channel.viewerCount,
      isLive: channel.isLive, chatroomID: nil, imageURL: channel.profileImageURL)
    source.thumbnailURL = channel.thumbnailURL
    source.youtubeTarget = channel.youtubeTarget
    return source
  }

  static func interleave(_ first: [FollowedChannel], _ second: [FollowedChannel]) -> [FollowedChannel] {
    interleave(first, second, id: \.channelKey)
  }

  static func interleave<Item>(_ first: [Item], _ second: [Item], id: KeyPath<Item, String>) -> [Item] {
    var result: [Item] = []
    var seen = Set<String>()
    for index in 0..<max(first.count, second.count) {
      for list in [first, second] where index < list.count {
        let item = list[index]
        if seen.insert(item[keyPath: id]).inserted { result.append(item) }
      }
    }
    return result
  }
}

@MainActor
@Observable
final class KickDiscoveryService {
  let follows: KickFollowingStore
  var isConnected: Bool { StreamPlatformPreferences.shared.selection.includesKick && follows.isConnected }
  private(set) var directory: [KickChannel] = []
  private(set) var recommended: [KickChannel] = []
  private(set) var links: [String: String] = [:]
  private(set) var youtubeTargets: [String: String] = [:]
  private(set) var rosterUpdatedAt: Date?
  var awaitingInitialRoster: Bool {
    guard StreamPlatformPreferences.shared.selection.includesKick else { return false }
    if follows.document == nil { return !follows.hasLoaded }
    return isConnected && follows.document?.follows.isEmpty == false
      && (loadedConnection != follows.document?.connectionID || rosterUpdatedAt == nil)
  }
  private var storedErrorMessage: String?
  private(set) var errorMessage: String? {
    get { StreamPlatformPreferences.shared.selection.includesKick ? storedErrorMessage : nil }
    set { storedErrorMessage = newValue }
  }
  private(set) var isRefreshing = false
  private(set) var lastUpdatedAt: Date?
  private var epoch = UUID()
  private var loadedConnection: UUID?
  private var loadedRoster: [KickFollow] = []
  private var nextLinkAttempt: [String: Date] = [:]
  private let knownLinks: [String: String]
  private let load: @Sendable (String) async throws -> KickChannel
  private let resolve: @MainActor @Sendable (PlatformLiveTarget) async throws -> CreatorLiveSources
  private static let logger = Logger(subsystem: "com.thatcube.Strozz", category: "kick-discovery")

  init(follows: KickFollowingStore,
       load: @escaping @Sendable (String) async throws -> KickChannel = { try await KickPlaybackService.channel($0) },
       resolve: @escaping @MainActor @Sendable (PlatformLiveTarget) async throws -> CreatorLiveSources = CreatorSourceResolver.resolve,
       knownLinks: [String: String]? = nil) {
    self.follows = follows
    self.load = load
    self.resolve = resolve
    self.knownLinks = knownLinks ?? KickAliasService().aliases
    resetLinks()
  }

  func accountChanged() {
    epoch = UUID()
    loadedConnection = nil
    loadedRoster = []
    directory = []
    recommended = []
    youtubeTargets = [:]
    rosterUpdatedAt = nil
    resetLinks()
    nextLinkAttempt = [:]
    errorMessage = nil
    lastUpdatedAt = nil
    isRefreshing = false
  }

  private func resetLinks() {
    let savedLinks = CreatorLiveSession.SavedLinks()
    var updated = knownLinks
    for login in knownLinks.keys {
      let root = PlatformLiveTarget(platform: .twitch, channel: login)
      if let saved = savedLinks.sources(for: root) { updated[login] = saved.kick }
    }
    links = updated
  }

  private func updateSources(_ sources: CreatorLiveSources, login: String) {
    if links[login] != sources.kick { links[login] = sources.kick }
    if youtubeTargets[login] != sources.youtube { youtubeTargets[login] = sources.youtube }
  }

  private func updateYouTubeTargets(_ channels: [KickChannel]) {
    for channel in channels {
      let key = "kick:\(channel.slug)"
      if youtubeTargets[key] != channel.youtubeTarget { youtubeTargets[key] = channel.youtubeTarget }
    }
  }

  func applyRoster() {
    let document = follows.document
    if loadedConnection != document?.connectionID {
      accountChanged()
      loadedConnection = document?.connectionID
    }
    let roster = document?.follows ?? []
    guard loadedRoster != roster else { return }
    epoch = UUID()
    isRefreshing = false
    if loadedRoster.isEmpty { rosterUpdatedAt = nil }
    lastUpdatedAt = nil
    loadedRoster = roster
    let previous = Dictionary(directory.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
    directory = roster.map { previous[$0.slug] ?? $0.channel }
  }

  func mergedFollowing(_ twitch: [FollowedChannel], liveOnly: Bool = false) -> [FollowedChannel] {
    let selection = StreamPlatformPreferences.shared.selection
    let visible = selection.filter(twitch)
    let followedPeers = Set(visible.filter { $0.platform == .twitch && $0.isLive }.compactMap { links[$0.channelKey] })
    let peers = recommended.filter { followedPeers.contains($0.slug) && $0.isLive }
    let followedKeys = Set(directory.map(\.slug)).union(visible.filter { $0.platform == .kick }.map(\.login))
    return KickUnifiedFeed.merge(twitch: visible,
      kick: selection.includesKick ? directory + peers : [], links: links)
      .filter { $0.platform != .kick || followedKeys.contains($0.login) }
      .filter { !liveOnly || $0.isLive }
      .sorted {
        if $0.isLive != $1.isLive { return $0.isLive }
        if $0.isLive {
          let first = $0.combinedViewerCount, second = $1.combinedViewerCount
          if first != second { return (first ?? 0) > (second ?? 0) }
        }
        return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
      }
  }

  func mergedRecommendations(_ twitch: [FollowedChannel], blocked: Set<String> = [],
                             includeNew: Bool = true) -> [FollowedChannel] {
    var links = self.links
    for channel in twitch where channel.platform == .twitch {
      if let slug = channel.kick?.slug { links[channel.channelKey] = slug }
    }
    let counterparts = Set(twitch.compactMap { links[$0.login.lowercased()] })
    let candidates = (includeNew ? recommended : recommended + directory)
      .filter { $0.isLive && (includeNew || counterparts.contains($0.slug)) }
    let selection = StreamPlatformPreferences.shared.selection
    var merged = KickUnifiedFeed.merge(twitch: selection.filter(twitch),
      kick: selection.includesKick ? candidates : [], links: links)
    if !blocked.isEmpty {
      let identities = KickUnifiedFeed.Identities(links)
      merged.removeAll { !identities.keys(for: $0).isDisjoint(with: blocked) }
    }
    if !includeNew { return KickUnifiedFeed.preservingOrder(of: twitch, merged: merged, links: links) }
    return KickUnifiedFeed.interleave(
      merged.filter { $0.platform != .kick }, merged.filter { $0.platform == .kick })
  }

  func refresh(twitch: [FollowedChannel], force: Bool = false, preservingRecommendations: Bool = false) async {
    let selection = StreamPlatformPreferences.shared.selection
    guard selection.includesKick else {
      accountChanged()
      return
    }
    applyRoster()
    guard !isRefreshing, force || Date().timeIntervalSince(lastUpdatedAt ?? .distantPast) >= 60 else { return }
    let request = epoch
    isRefreshing = true
    defer { if epoch == request { isRefreshing = false } }
    let roster = follows.document?.follows ?? []
    let rosterSlugs = Set(roster.map(\.slug))
    var seen = Set<String>()
    let candidates = twitch.sorted {
      if $0.isLive != $1.isLive { return $0.isLive }
      return ($0.kick != nil || $0.kickTarget != nil) && $1.kick == nil && $1.kickTarget == nil
    }.filter {
      selection.includesTwitch
        && $0.platform == .twitch && seen.insert($0.login.lowercased()).inserted
    }

    // Reuse explicit links already saved by Stream Source before doing any
    // background identity discovery. Spread uncached profile reads over refreshes.
    let savedLinks = CreatorLiveSession.SavedLinks()
    for channel in candidates {
      let root = PlatformLiveTarget(platform: .twitch, channel: channel.login)
      if let saved = savedLinks.sources(for: root) {
        updateSources(saved, login: channel.channelKey)
        nextLinkAttempt[channel.login.lowercased()] = .distantFuture
      } else if let known = knownLinks[channel.login.lowercased()] {
        if links[channel.channelKey] != known { links[channel.channelKey] = known }
        nextLinkAttempt[channel.login.lowercased()] = .distantFuture
      } else if let slug = channel.kick?.slug ?? channel.kickTarget, !knownLinks.values.contains(slug) {
        links[channel.channelKey] = slug
        nextLinkAttempt[channel.channelKey] = Date().addingTimeInterval(3600)
      }
    }
    let loaded = await Self.loadChannels(roster.map(\.slug), load: load) {
      self.epoch == request && StreamPlatformPreferences.shared.selection == selection
    }
    guard epoch == request, !Task.isCancelled,
          StreamPlatformPreferences.shared.selection == selection else { return }
    let previous = Dictionary((directory + recommended).map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
    let updatedDirectory = roster.map { loaded.channels[$0.slug] ?? previous[$0.slug] ?? $0.channel }
    if lastUpdatedAt == nil || directory.filter(\.isLive).map(\.slug) != updatedDirectory.filter(\.isLive).map(\.slug) {
      rosterUpdatedAt = Date()
    }
    if directory != updatedDirectory { directory = updatedDirectory }
    updateYouTubeTargets(directory)
    errorMessage = loaded.failures == 0 ? nil
      : String(localized: "Some Kick channels couldn't be refreshed. Showing their last known status.")

    // Follow liveness is visible before slower creator-profile discovery.
    let missing = candidates.filter {
      Date() >= (nextLinkAttempt[$0.login.lowercased()] ?? .distantPast)
    }.sorted {
      let first = rosterSlugs.contains($0.login.lowercased())
      let second = rosterSlugs.contains($1.login.lowercased())
      return first && !second
    }.prefix(24)
    let resolve = self.resolve
    let logger = Self.logger
    await withTaskGroup(of: (String, CreatorLiveSources?).self) { group in
      var iterator = missing.makeIterator()
      func enqueue(_ channel: FollowedChannel) {
        group.addTask {
          do {
            let sources = try await resolve(.init(platform: .twitch, channel: channel.login))
            return (channel.channelKey, sources)
          } catch {
            if !(error is CancellationError) {
              logger.warning("Kick creator link unavailable: \((error as NSError).domain) \((error as NSError).code)")
            }
            return (channel.channelKey, nil)
          }
        }
      }
      for _ in 0..<4 { if let channel = iterator.next() { enqueue(channel) } }
      for await (login, sources) in group {
        guard epoch == request, !Task.isCancelled,
              StreamPlatformPreferences.shared.selection == selection else { group.cancelAll(); break }
        nextLinkAttempt[login] = Date().addingTimeInterval(sources != nil ? 86_400 : 300)
        if let sources { updateSources(sources, login: login) }
        if let channel = iterator.next() { enqueue(channel) }
      }
    }
    guard epoch == request, !Task.isCancelled,
          StreamPlatformPreferences.shared.selection == selection else { return }
    var suggested = Set(candidates.compactMap { links[$0.login.lowercased()] })
    if preservingRecommendations { suggested.formUnion(recommended.map(\.slug)) }
    suggested.subtract(rosterSlugs)
    let suggestions = await Self.loadChannels(suggested.sorted(), load: load) {
      self.epoch == request && StreamPlatformPreferences.shared.selection == selection
    }
    guard epoch == request, !Task.isCancelled,
          StreamPlatformPreferences.shared.selection == selection else { return }
    let updatedRecommendations = suggested.sorted().compactMap { suggestions.channels[$0] ?? previous[$0] }.filter(\.isLive)
    if recommended != updatedRecommendations { recommended = updatedRecommendations }
    updateYouTubeTargets(recommended)
    let failures = loaded.failures + suggestions.failures
    errorMessage = failures == 0 ? nil
      : String(localized: "Some Kick channels couldn't be refreshed. Showing their last known status.")
    if failures > 0 { Self.logger.warning("Kick metadata refresh failed for \(failures) channels") }
    lastUpdatedAt = Date()
  }

  static func loadChannels(
    _ slugs: [String], load: @escaping @Sendable (String) async throws -> KickChannel,
    isCurrent: @MainActor () -> Bool
  ) async -> (channels: [String: KickChannel], failures: Int) {
    await withTaskGroup(of: (String, KickChannel?).self) { group in
      var iterator = slugs.makeIterator()
      func enqueue(_ slug: String) {
        group.addTask {
          do { return (slug, try await load(slug)) }
          catch { return (slug, nil) }
        }
      }
      for _ in 0..<4 { if let slug = iterator.next() { enqueue(slug) } }
      var channels: [String: KickChannel] = [:]
      var failures = 0
      for await (slug, channel) in group {
        if Task.isCancelled || !isCurrent() { group.cancelAll(); break }
        if let channel { channels[slug] = channel } else { failures += 1 }
        if let next = iterator.next() { enqueue(next) }
      }
      return (channels, failures)
    }
  }
}
