import Foundation

/// App-level composition root.
///
/// Owns the long-lived, app-global services as a single injectable object so
/// their lifetime is bound to the *app* rather than to whichever screen happens
/// to be on-screen. Previously `HomeView` was the de-facto composition root: it
/// instantiated these services as `@State`, tying their lifetime to one view and
/// prop-drilling them into children. They now live here, are created once in
/// `StrozzApp`, and are injected into the view tree with `.environment(_:)`. Views
/// read them with `@Environment(AppEnvironment.self)`.
///
/// Only genuinely app-global services live here. Screen-scoped services (e.g.
/// `BrowseService`, `SearchService`, a channel page's profile/content services,
/// or a single player session's state) stay owned by their view, since their
/// lifetime is correctly bound to that screen.
///
/// Intentionally plain Swift + Observation with no tvOS-only APIs, so it can back
/// an iOS target later without modification.
@MainActor
@Observable
final class AppEnvironment {
  #if DEBUG
  /// Hardware integration tests reuse the real scene instead of starting a second auth coordinator.
  static weak var playbackTestEnvironment: AppEnvironment?
  #endif
  /// Twitch account / OAuth session.
  let auth = TwitchAuthSession()
  let watchRewards = TwitchWatchRewardsSession()
  let accountSync = TwitchAccountSync()
  /// The viewer's followed channels (live + offline) and their liveness.
  let follows = FollowedChannelsService()
  /// Anonymous "popular / top streams" recommendations and categories.
  let recommendations = RecommendationsService()
  let kickFollows = KickFollowingStore()
  let kickDiscovery: KickDiscoveryService
  /// On-device personalized recommendations derived from follows + history.
  let personalized = PersonalizedRecommendationsService()
  /// On-device watch history feeding personalization.
  let watchHistory = WatchHistoryService()
  /// "Not interested" feedback used to filter recommendations.
  let feedback = RecommendationFeedbackService()
  /// Streamer affinity signals for personalization.
  let affinity = StreamerAffinityService()
  let cardViewers: YouTubeConcurrentViewersService
  /// Active theme selection + palette resolution.
  let themeManager = ThemeManager()
  /// Night Shift warm-wash schedule + live tint.
  let nightShift = NightShiftManager()
  /// Watches followed channels for "just went live" toasts.
  let goLive = GoLiveWatcher()
  /// Explicit go-live notification opt-in and channel selections.
  let goLiveSettings = GoLiveNotificationSettings()

  init() {
    kickDiscovery = KickDiscoveryService(follows: kickFollows)
    cardViewers = YouTubeConcurrentViewersService(kick: kickDiscovery)
    goLive.notificationSettings = goLiveSettings
  }
}
