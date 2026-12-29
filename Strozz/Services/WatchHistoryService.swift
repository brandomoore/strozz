import Foundation
import Observation

/// User-facing preference keys for personalization. Kept in a non-isolated enum
/// so SwiftUI `@AppStorage` and other call sites can reference the key without
/// touching the `@MainActor`-isolated service.
enum RecommendationPreferences {
  /// Whether personalized "Recommended for you" is on. Defaults to enabled.
  static let enabledDefaultsKey = PersistenceKey.personalizedRecommendationsEnabled
}

/// Sampled by the players' existing one-second observers. Never credit time
/// across suspension, stalls, source changes or an inactive player.
struct RecommendationWatch {
  private var key: String?
  private var lastTick: TimeInterval?
  private var seconds: TimeInterval = 0

  mutating func qualifies(_ channelKey: String, playing: Bool,
                          uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
    if key != channelKey {
      self = Self()
      key = channelKey
    }
    defer { lastTick = playing ? uptime : nil }
    guard playing, let lastTick, seconds < 120 else { return false }
    let elapsed = uptime - lastTick
    guard elapsed > 0, elapsed < 3 else { return false }
    seconds += elapsed
    return seconds >= 120
  }
}

struct WatchDay: Codable, Sendable {
  let date: Date
  let category: String
  let topics: [String]

  static func topics(in title: String) -> Set<String> {
    var tokens = RecommendationFeedbackService.tokens(in: title)
    // Short community labels are often omitted by general title tokenizers.
    for word in title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
      if word == "rp" { tokens.insert("roleplay") }
    }
    if tokens.remove("speedruns") != nil { tokens.insert("speedrun") }
    if tokens.remove("speedrunning") != nil { tokens.insert("speedrun") }
    return tokens
  }
}

/// One channel the viewer has watched, used purely to personalize recommendations.
struct WatchHistoryEntry: Codable, Identifiable, Sendable {
  var id: String { channelKey }
  var login: String
  var displayName: String
  var gameName: String
  var viewerCount: Int?
  var lastWatchedAt: Date
  var watchCount: Int
  var sourcePlatform: LivePlatform? = nil
  var days: [WatchDay]? = nil
  var legacyLastWatchedAt: Date? = nil
  var legacyWatchCount: Int? = nil
  var platform: LivePlatform { sourcePlatform ?? .twitch }
  var channelKey: String { platform == .twitch ? login.lowercased() : "\(platform.rawValue):\(login.lowercased())" }

  func creatorWeight(now: Date) -> Double {
    // Older builds stored opens, not duration or game history. Keep only a
    // modest creator signal for repeat visits, never infer games from them.
    let dates = Set((days ?? []).map(\.date).filter { now.timeIntervalSince($0) < 60 * 86400 })
    guard dates.count >= 2 else {
      let count = days == nil ? watchCount : legacyWatchCount ?? 0
      let age = max(0, now.timeIntervalSince(legacyLastWatchedAt ?? lastWatchedAt)) / 86400
      return count >= 3 && age < 45 ? min(2, Double(count) / 4) * exp2(-age / 14) : 0
    }
    return dates.reduce(0) { sum, date in
      let age = max(0, now.timeIntervalSince(date)) / 86400
      return sum + exp2(-age / 14)
    }
  }
}

/// Records which channels the viewer watches so recommendations can reflect their
/// actual taste — **entirely on-device**.
///
/// History and watch counts stay in this device's `UserDefaults` and can be
/// disabled or cleared in Settings. Discovery requests channel/category metadata
/// from the respective platforms; it does not upload the stored history.
@MainActor
@Observable
final class WatchHistoryService {
  private let storageKey: String
  private static let maxEntries = 120

  private var storedEntries: [WatchHistoryEntry] = []
  private(set) var revision = 0
  var entries: [WatchHistoryEntry] {
    storedEntries.filter { StreamPlatformPreferences.shared.selection.includes($0.platform) }
  }

  /// On-device personalization switch, mirrored from `UserDefaults` so the
  /// Settings toggle and this service always agree. Defaults to on.
  var isEnabled: Bool {
    UserDefaults.standard.object(forKey: RecommendationPreferences.enabledDefaultsKey) as? Bool ?? true
  }

  init(storageKey: String = PersistenceKey.watchHistoryEntries) {
    self.storageKey = storageKey
    load()
  }

  /// Records a watch of `channel`. No-op when personalization is disabled or the
  /// channel has no login. Existing channels are bumped to most-recent.
  func record(_ channel: FollowedChannel, now: Date = Date()) {
    guard isEnabled, channel.platform == .twitch || channel.platform == .kick else { return }
    let login = channel.login.lowercased()
    guard !login.isEmpty else { return }

    if let index = storedEntries.firstIndex(where: { $0.channelKey == channel.channelKey }) {
      var entry = storedEntries.remove(at: index)
      if entry.days == nil, entry.watchCount >= 3 {
        entry.legacyLastWatchedAt = entry.lastWatchedAt
        entry.legacyWatchCount = entry.watchCount
      }
      entry.lastWatchedAt = now
      entry.watchCount += 1
      entry.displayName = channel.displayName
      if !channel.gameName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        entry.gameName = channel.gameName
      }
      if let viewers = channel.combinedViewerCount { entry.viewerCount = viewers }
      storedEntries.insert(entry, at: 0)
    } else {
      storedEntries.insert(
        WatchHistoryEntry(
          login: login,
          displayName: channel.displayName,
          gameName: channel.gameName,
          viewerCount: channel.combinedViewerCount,
          lastWatchedAt: now,
          watchCount: 1,
          sourcePlatform: channel.platform
        ),
        at: 0
      )
    }

    let day = Calendar.current.startOfDay(for: now)
    let category = channel.gameName.trimmingCharacters(in: .whitespacesAndNewlines)
    var days = storedEntries[0].days ?? []
    days.removeAll { $0.date == day && $0.category.caseInsensitiveCompare(category) == .orderedSame }
    let topics = WatchDay.topics(in: channel.title).sorted().prefix(12)
    days.insert(WatchDay(date: day, category: category, topics: Array(topics)), at: 0)
    storedEntries[0].days = Array(days.prefix(24))
    if storedEntries.count > Self.maxEntries {
      storedEntries = Array(storedEntries.prefix(Self.maxEntries))
    }
    persist()
  }

  /// Permanently forgets all watch history from this device.
  func clear() {
    storedEntries = []
    persist()
  }

  /// Twitch-only logins for callers of the Twitch affinity API.
  var recentLogins: [String] {
    entries.filter { $0.platform == .twitch }.map(\.login)
  }

  func regulars(now: Date = Date()) -> [WatchHistoryEntry] {
    entries.map { (entry: $0, weight: $0.creatorWeight(now: now)) }
      .filter { $0.weight >= 0.5 }
      .sorted { ($0.weight, $0.entry.lastWatchedAt) > ($1.weight, $1.entry.lastWatchedAt) }
      .map(\.entry)
  }

  // MARK: - Persistence (local UserDefaults only)

  private func load() {
    if let decoded: [WatchHistoryEntry] = Defaults.load(forKey: storageKey) {
      storedEntries = decoded
    }
  }

  /// Serial queue so JSON encoding and the UserDefaults write happen off the
  /// main thread while preserving write order.
  private static let persistQueue = DispatchQueue(
    label: "com.thatcube.Strozz.watchHistory.persist", qos: .utility)

  private func persist() {
    revision &+= 1
    let snapshot = storedEntries
    let key = storageKey
    Self.persistQueue.async {
      Defaults.save(snapshot, forKey: key)
    }
  }
}
