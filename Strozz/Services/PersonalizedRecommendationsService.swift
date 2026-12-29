import Foundation
import Observation

/// Powers the Home tab's "Recommended for you" rail with *genuinely personalized*
/// suggestions, not a top-streamers list.
///
/// It blends the viewer's signals — the categories of the channels they **follow**
/// and the categories they actually **watch** (recency-weighted, on-device) — into
/// a single "taste profile", then runs that profile through the same multi-signal
/// `SimilarChannelsEngine` used for "More like this". The result is live channels
/// similar to what the viewer already enjoys, with channels they already follow
/// removed (those have their own rail) and similarly-sized peers favored over the
/// few mega-streamers that top every directory.
@MainActor
@Observable
final class PersonalizedRecommendationsService {
  private var storedChannels: [FollowedChannel] = []
  private(set) var channels: [FollowedChannel] {
    get { StreamPlatformPreferences.shared.selection.filter(storedChannels) }
    set { storedChannels = newValue }
  }
  private(set) var isLoading = false
  private(set) var lastUpdatedAt: Date?
  private var refreshID = UUID()
  @ObservationIgnored private var mergeDiscovery: (([FollowedChannel]) -> [FollowedChannel])?
  @ObservationIgnored private var removed: Set<String> = []

  /// Generic catch-all categories ("Just Chatting", etc.) say little about taste,
  /// so they're heavily discounted — same rationale as the channel-DNA engine.
  private static let genericWeight = 0.15

  /// Mix creator connections with community picks rather than front-loading them.
  private static let maxAffinityPicks = 6
  private static let maxAffinityCandidates = 30

  /// Rebuilds recommendations from the current follows and watch history. Clears
  /// the rail when personalization is disabled or there isn't enough signal yet.
  func refresh(
    follows: [FollowedChannel],
    followedCategories: [String: Int],
    followedLogins: Set<String>,
    history: WatchHistoryService,
    discovery: RecommendationsService,
    feedback: RecommendationFeedback = .empty,
    affinity: StreamerAffinityMap = .empty
  ) async {
    let request = UUID()
    refreshID = request
    removed.removeAll()
    guard history.isEnabled else {
      mergeDiscovery = nil
      channels = []
      isLoading = false
      lastUpdatedAt = Date()
      return
    }

    isLoading = true
    defer {
      if refreshID == request {
        isLoading = false
        lastUpdatedAt = Date()
      }
    }

    let now = Date()
    let regulars = history.regulars(now: now).filter { !feedback.blockedLogins.contains($0.channelKey) }
    let profile = Self.buildProfile(
      follows: follows, followedCategories: followedCategories,
      entries: history.entries.filter { !feedback.blockedLogins.contains($0.channelKey) }, now: now)

    // Channels the viewer already follows or marked "Not interested" never
    // belong in the rail. Combine the full follow list (online + offline) with
    // the currently-live follows so nothing they follow can slip in.
    let exclude = followedLogins
      .union(follows.map(\.channelKey))
      .union(regulars.map(\.channelKey))
      .union(feedback.blockedLogins)

    // Two parallel sources:
    //  • Category engine — live peers that share the viewer's taste in *games*.
    //  • Affinity expansion — similar streamers of the channels the viewer
    //    actually watches, regardless of category, from the public creator
    //    similarity graph. This is what lets a variety
    //    streamer surface a friend who streams something else entirely.
    let neighbors = Self.affinityCandidates(
      regulars: regulars, follows: followedLogins.union(follows.map(\.channelKey)),
      affinity: affinity, exclude: exclude, blocked: feedback.blockedLogins)
    let discoveryFeedback = RecommendationFeedback(blockedLogins: exclude, mutedTitleTokens: feedback.mutedTitleTokens)

    async let categoryRecs: [FollowedChannel] = profile.categoryWeights.isEmpty
      ? []
      : SimilarChannelsEngine.recommend(
          using: profile, seedLimit: 6, resultLimit: 18, maxPerCategory: 3, feedback: discoveryFeedback)
    async let affinityRecs = SimilarChannelsEngine.liveChannels(forLogins: neighbors)

    let recommended = await categoryRecs
    let live = await affinityRecs
    let related = neighbors.compactMap { login in live.first { $0.channelKey == login } }
    guard !Task.isCancelled, refreshID == request else { return }
    mergeDiscovery = { current in
      let matches = Self.communityPicks(current, profile: profile, feedback: discoveryFeedback)
      return Self.merge(follows: follows, related: related, recommended: recommended,
        matches: matches, exclude: exclude)
    }
    updateDiscovery(discovery.communityCandidates)
  }

  /// Discovery and personalization load concurrently. Recombine whichever
  /// finishes last without repeating the category or affinity requests.
  func updateDiscovery(_ current: [FollowedChannel]) {
    guard let mergeDiscovery else { return }
    channels = mergeDiscovery(current).filter { !removed.contains($0.channelKey) }
  }

  private static func merge(follows: [FollowedChannel], related: [FollowedChannel],
    recommended: [FollowedChannel], matches: [FollowedChannel], exclude: Set<String>) -> [FollowedChannel] {
    var picks = related
    for (index, match) in matches.enumerated() {
      picks.insert(match, at: min(index * 2 + 1, picks.count))
    }

    // Leave space for new communities even when many related creators are live.
    let identities = KickUnifiedFeed.Identities(KickUnifiedFeed.confirmedLinks(for: follows + picks + recommended))
    var seen = exclude
    var merged: [FollowedChannel] = []
    var order = recommended
    for (index, pick) in picks.prefix(Self.maxAffinityPicks).enumerated() {
      order.insert(pick, at: min(index * 3, order.count))
    }
    for channel in order {
      let keys = identities.keys(for: channel)
      guard keys.isDisjoint(with: seen) else { continue }
      seen.formUnion(keys)
      merged.append(channel)
      if merged.count >= 18 { break }
    }
    return merged
  }

  /// Find creators outside the small curated graph and outside the usual
  /// games. Require two recurring cues, not just one coincidental title word.
  static func communityPicks(
    _ discovery: [FollowedChannel], profile: ChannelSignals, feedback: RecommendationFeedback
  ) -> [FollowedChannel] {
    guard profile.topics.count >= 2 else { return [] }
    return Array(discovery.lazy.filter { channel in
      guard channel.isLive, !channel.hasUnsupportedLiveProtection,
        !feedback.blockedLogins.contains(channel.channelKey),
        profile.categoryWeights[channel.gameName] == nil else { return false }
      let words = WatchDay.topics(in: channel.title)
      return words.isDisjoint(with: feedback.mutedTitleTokens.keys)
        && words.intersection(profile.topics).count >= 2
    }.prefix(2))
  }

  /// Immediately drops a channel from the current rail without a network refresh,
  /// so a "Not interested" tap removes the card instantly. A later refresh keeps
  /// it gone via the blocklist.
  func remove(login: String) {
    let key = login.lowercased()
    removed.insert(key)
    channels.removeAll { $0.channelKey == key }
  }

  /// Combine independent endorsements before spending the bounded live lookup.
  /// Unmapped creators don't consume slots, and offline follows can contribute.
  static func affinityCandidates(
    regulars: [WatchHistoryEntry], follows: Set<String>, affinity: StreamerAffinityMap,
    exclude: Set<String>, blocked: Set<String>
  ) -> [String] {
    var weights = [String: Double]()
    for login in follows where !affinity.similar(to: login).isEmpty { weights[login] = 1 }
    for (rank, entry) in regulars.filter({ $0.platform == .twitch }).enumerated() {
      weights[entry.channelKey] = 1 + 2 / sqrt(Double(rank + 1))
    }
    var votes = [String: Double]()
    for seed in weights.keys.sorted() where !blocked.contains(seed) {
      for (rank, neighbor) in affinity.similar(to: seed).enumerated() where !exclude.contains(neighbor) {
        votes[neighbor, default: 0] += weights[seed, default: 0] / sqrt(Double(rank + 1))
      }
    }
    return votes.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
      .prefix(maxAffinityCandidates).map(\.key)
  }

  // MARK: - Taste profile

  static func buildProfile(
    follows: [FollowedChannel],
    followedCategories: [String: Int],
    entries: [WatchHistoryEntry], now: Date
  ) -> ChannelSignals {
    // Follow signal: prefer the full follow list (online + offline) when we have
    // it; otherwise fall back to the categories of currently-live follows.
    var followRaw: [String: Double] = [:]
    if followedCategories.isEmpty {
      for channel in follows {
        let game = channel.gameName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !game.isEmpty, game.caseInsensitiveCompare("live") != .orderedSame else { continue }
        followRaw[game, default: 0] += 1
      }
    } else {
      for (game, count) in followedCategories {
        let name = game.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { continue }
        followRaw[name, default: 0] += Double(count)
      }
    }

    for channel in follows where channel.platform == .kick && !followedCategories.isEmpty {
      let game = channel.gameName.trimmingCharacters(in: .whitespacesAndNewlines)
      if !game.isEmpty { followRaw[game, default: 0] += 1 }
    }
    // A whole event (even across many channels) gets one vote per day.
    // Apply the confidence floor BEFORE normalization so stale games expire.
    var games: [String: Set<Date>] = [:]
    var topics: [String: Set<Date>] = [:]
    for entry in entries {
      for day in entry.days ?? [] where now.timeIntervalSince(day.date) < 42 * 86400 {
        if !day.category.isEmpty, day.category.lowercased() != "live" {
          games[day.category, default: []].insert(day.date)
        }
        for token in day.topics { topics[token, default: []].insert(day.date) }
      }
    }
    func strength(_ days: Set<Date>) -> Double {
      guard days.count >= 2 else { return 0 }
      let score = days.reduce(0.0) { $0 + exp2(-max(0, now.timeIntervalSince($1)) / (10 * 86400)) }
      return score >= 1.25 ? score : 0
    }
    let watched = games.mapValues(strength).filter { $0.value > 0 }
    let reinforced = !watched.isEmpty || followRaw.values.contains { $0 >= 2 }
    var combined = watched
    for (game, count) in followRaw where count >= 2 || !reinforced || watched[game] != nil {
      combined[game, default: 0] += min(3, sqrt(count))
    }
    for game in combined.keys where ChannelContentService.isGeneric(game) {
      combined[game, default: 0] *= genericWeight
    }
    var recurring = Set(topics.filter { strength($0.value) > 0 }.keys)
    var followTopics: [String: Int] = [:]
    for channel in follows where combined[channel.gameName] != nil {
      for topic in WatchDay.topics(in: channel.title) { followTopics[topic, default: 0] += 1 }
    }
    recurring.formUnion(followTopics.filter { $0.value >= 2 }.keys)
    let regulars = entries.filter { $0.creatorWeight(now: now) >= 0.5 }
    return ChannelSignals(login: "", categoryWeights: normalize(combined), language: nil,
      tags: [], viewerTier: medianTier(follows: follows, regulars: regulars), topics: recurring)
  }

  /// Scales a weight map so its strongest entry is 1.0; empty in, empty out.
  private static func normalize(_ weights: [String: Double]) -> [String: Double] {
    let maxWeight = weights.values.max() ?? 0
    return maxWeight > 0 ? weights.mapValues { $0 / maxWeight } : [:]
  }

  /// Median concurrent-viewer count across the channels the viewer follows and
  /// watches — the audience size their recommendations should gravitate toward.
  private static func medianTier(follows: [FollowedChannel], regulars: [WatchHistoryEntry]) -> Int? {
    var counts = follows.compactMap(\.viewerCount).filter { $0 > 0 }
    counts.append(contentsOf: regulars.compactMap(\.viewerCount).filter { $0 > 0 })
    guard !counts.isEmpty else { return nil }
    counts.sort()
    let mid = counts.count / 2
    return counts.count.isMultiple(of: 2) ? (counts[mid - 1] + counts[mid]) / 2 : counts[mid]
  }
}
