import Foundation
import Observation
import UIKit

enum ChatReadabilityMode: String, CaseIterable {
  case comfortable
  case balanced
  case compact

  var title: String {
    switch self {
    case .comfortable: return "Comfortable"
    case .balanced: return "Balanced"
    case .compact: return "Compact"
    }
  }
}

/// User-adjustable width of the docked chat panel.
enum ChatWidthMode: String, CaseIterable {
  case narrow
  case medium
  case wide
  case extraWide

  var title: String {
    switch self {
    case .narrow: return "Narrow"
    case .medium: return "Medium"
    case .wide: return "Wide"
    case .extraWide: return "Extra Wide"
    }
  }

  var width: CGFloat {
    switch self {
    case .narrow: return 380
    case .medium: return 460
    case .wide: return 560
    case .extraWide: return 680
    }
  }
}

/// Where the chat panel is positioned relative to the video.
enum ChatLayoutMode: String, CaseIterable {
  /// Chat docks beside the video; the video shrinks to make room.
  case side
  /// Chat floats translucently on top of a full-width video.
  case overlay
  /// Chat floats on top of a full-width video as a rounded Liquid Glass panel.
  case glass

  var title: String {
    switch self {
    case .side: return "Side"
    case .overlay: return "Overlay"
    case .glass: return "Glass"
    }
  }

  /// Whether the chat floats on top of a full-width video (vs. docking beside it).
  var isOverlay: Bool {
    switch self {
    case .side: return false
    case .overlay, .glass: return true
    }
  }
}

/// Carries the info from a Twitch raid USERNOTICE.
struct RaidEvent: Equatable {
  let login: String
  let displayName: String
  let viewerCount: Int
}

/// Reads a Twitch channel's chat anonymously over IRC-via-WebSocket.
///
/// No login or token required: we connect as a `justinfan` guest, request the
/// `twitch.tv/tags` capability (for display names + colors), and parse PRIVMSG
/// lines into `ChatMessage`s. Sending messages is intentionally out of scope.
///
/// The concerns are split across sibling files: IRC transport + line parsing
/// (`ChatService+IRC`), the experimental YouTube merge path
/// (`ChatService+YouTube`), stream-sync buffering (`ChatService+Sync`), and
/// emote/cheermote tokenization (`ChatService+Catalog`). This file owns the
/// observable state and the connect/disconnect/configuration lifecycle.
@MainActor
@Observable
final class ChatService {
  /// Rolling buffer of the most recent messages (oldest first).
  var messages: [ChatMessage] = []
  var isConnected = false
  private(set) var emoteURLs: [String: URL] = [:]
  private(set) var emoteCatalogNeedsRetry = false
  private(set) var isLoadingEmoteCatalog = false
  @ObservationIgnored var emoteCatalogTask: Task<Void, Never>?
  private(set) var badgeURLs: [String: URL] = [:]
  private(set) var cheermotes: [Cheermote] = []
  private(set) var condensedMessagesCount = 0
  var youtubeStatusMessage: String?
  /// Concurrent viewers from the merged chat's live watch page, when known.
  var youtubeConcurrentViewers: Int?
  var kickStatusMessage: String?
  var kickIsConnected = false
  /// Set when a raid USERNOTICE arrives. Cleared by the consumer after handling.
  var pendingRaid: RaidEvent?

  /// Number of messages currently held back by stream-sync delay (not yet shown).
  var pendingSyncMessageCount = 0

  /// When true, incoming messages are held for `chatSyncDelaySeconds` before
  /// becoming visible, so chat aligns with the delayed video stream.
  var chatSyncEnabled = false
  /// How long (seconds) to hold incoming messages when sync is active.
  var chatSyncDelaySeconds: Double = 0
  /// Minimum delay for sync to actually hold messages; below this it's a no-op.
  let chatSyncMinDelaySeconds: Double = 0.75
  /// Hard ceiling on how many already-behind-the-playhead backlog messages we
  /// dump immediately on connect, so the panel seeds with recent context
  /// instead of a wall of history.
  let maxImmediateBacklogMessages = 8
  /// When a single batch would surface more than this many messages at once
  /// (e.g. the connect-time YouTube backlog + in-window fill), trickle them in
  /// over `immediateTrickleWindowSeconds` instead of dumping them all at once,
  /// so the opening reads like live chat scrolling in rather than a wall.
  let immediateTrickleThreshold = 4
  let immediateTrickleWindowSeconds: Double = 1.5
  let immediateTrickleMinIntervalSeconds: Double = 0.06

  /// Messages waiting out their sync delay before being shown (arrival order).
  var syncBuffer: [PendingChatMessage] = []
  var syncDrainTask: Task<Void, Never>?
  @ObservationIgnored var syncDrainDeadline: Date?

  let endpoint = URL(string: "wss://irc-ws.chat.twitch.tv:443")!

  /// Shared WebSocket transport: owns the reused `URLSession`, the socket task,
  /// and the exponential-backoff counter.
  let connection = WebSocketConnection()
  private var receiveTask: Task<Void, Never>?
  @ObservationIgnored var twitchHistoryTask: Task<Void, Never>?
  @ObservationIgnored var twitchHistoryIDs: Set<String> = []
  @ObservationIgnored var kickHistoryTask: Task<Void, Never>?
  @ObservationIgnored var sessionID = UUID()
  @ObservationIgnored var ircTransportID = UUID()
  @ObservationIgnored var ircHealth: ChatConnectionHealth?
  @ObservationIgnored var ircHealthTask: Task<Void, Never>?
  @ObservationIgnored var ircFailurePending = false
  @ObservationIgnored var ircReconnectCount = 0
  @ObservationIgnored var ircLastRecoveryReason: String?
  var channel: String?
  var hasSentJoin = false
  var hasCapAck = false
  var youtubeMergeEnabled = false
  var youtubeChannelOrURL = ""
  var youtubeReceiveTask: Task<Void, Never>?
  var youtubeSeenMessageIDs: Set<String> = []
  var youtubeSeenMessageOrder: [String] = []
  let youtubePollFallbackDelayMs: UInt64 = 1800
  let youtubePollMinDelayMs: UInt64 = 900
  let youtubeUserAgent =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"
  /// Experimental Kick live-chat merge state. Mirrors the YouTube merge path but
  /// rides Kick's Pusher WebSocket instead of polling. Owns its own socket so a
  /// Kick reconnect never disturbs the Twitch IRC connection.
  var kickMergeEnabled = false
  var kickChannelOrURL = ""
  let kickConnection = WebSocketConnection()
  var kickReceiveTask: Task<Void, Never>?
  var kickChatroomID: Int?
  var kickSubscribedChannel: String?
  /// Canonical slug + liveness captured when the channel API last resolved, so
  /// the status line can show *which* Kick channel we joined and whether it's
  /// actually live (rather than just "connected").
  var kickResolvedSlug: String?
  var kickResolvedIsLive = false
  /// Concurrent viewers on the resolved Kick livestream, captured from the
  /// channel API when it last resolved while live. `nil` when the channel was
  /// offline at resolve (or its count was unavailable), so the player never
  /// shows a Kick count for a channel that isn't live.
  var kickViewerCount: Int?
  var kickSeenMessageIDs: Set<String> = []
  var kickSeenMessageOrder: [String] = []
  /// Rolling cap on retained chat lines, adaptive to inbound rate. The live list
  /// backs a `LazyVStack`, and when the viewer scrolls back we materialise its
  /// rows and re-resolve the `scrollTo` offset every frame — work that scales
  /// with how many rows the buffer holds. The catch is that a row's *value* in
  /// scrollback collapses exactly when traffic is highest: at 350–400k viewers,
  /// 500 lines is only a few seconds of unreadable flood, so the deep buffer
  /// buys almost no real history while taxing every scroll frame. So we keep a
  /// generous window on calm channels (where lines are readable and scrollback
  /// is genuinely useful) and shrink it as the smoothed rate climbs, trading
  /// seconds-old flood nobody reads for smoother scrolling. The trim runs each
  /// flush, so on a busy stream the buffer is already small when the viewer
  /// freezes it to scroll — directly cutting the rows they page through.
  var maxBufferedMessages: Int {
    switch smoothedMessageRate {
    case ..<15: return 500
    case ..<30: return 400
    case ..<45: return 280
    default: return 200
    }
  }

  /// Background ingest stage: parses raw frames into `ChatMessage`s and computes
  /// their `segments` off the main actor, then hands finished batches back to the
  /// existing `enqueue()` → sync → `appendVisible` path. Serial, so order is
  /// preserved. See `ChatIngestPipeline`.
  let ingestPipeline = ChatIngestPipeline()
  @ObservationIgnored var communityGiftBatches: [String: (gifter: String, count: Int)] = [:]
  @ObservationIgnored var communityGiftBatchOrder: [String] = []

  // MARK: - Adaptive UI coalescing (frame-bucketed appends)

  /// Finished, segment-attached messages waiting to be folded into the
  /// observable `messages` array. Under load these accumulate for at most one
  /// display tick so a burst becomes a single array mutation (one `ForEach`
  /// diff) instead of one per batch; at low traffic the very next message
  /// flushes immediately, so a lone line on a small stream appears instantly.
  var pendingAppends: [ChatMessage] = []
  /// True while a coalesced flush is already scheduled for the current tick.
  var appendFlushScheduled = false
  /// Wall-clock of the last flush, used to flush instantly when the previous
  /// flush is already older than one tick (i.e. traffic is low).
  var lastAppendFlushAt: Date = .distantPast
  /// Adaptive coalescing window. At low traffic we flush at display rate so a
  /// lone line appears instantly and chat feels snappy. As the smoothed inbound
  /// rate climbs, we stretch the window so a burst folds into one `ForEach` diff
  /// + one `LazyVStack` layout pass instead of many — the dominant render cost on
  /// raided/huge (e.g. 350k-viewer) channels. 60 visual updates a second aren't
  /// humanly readable, so this trades imperceptible freshness for a 3–5× drop in
  /// render churn. The window only widens; it never adds latency at low traffic.
  var adaptiveCoalesceInterval: Double {
    switch smoothedMessageRate {
    case ..<15: return 1.0 / 60.0
    case ..<30: return 1.0 / 30.0
    case ..<45: return 1.0 / 20.0
    default: return 1.0 / 12.0
    }
  }
  /// Smoothed inbound message rate (msg/s), updated on each flush and used to
  /// decide whether to shed under extreme load.
  var smoothedMessageRate: Double = 0

  /// Sustained inbound rate (msg/s) above which we start shedding the oldest
  /// messages within an arriving burst. Far beyond a readable rate and well
  /// above any normal/small streamer, so below it every message renders.
  let extremeMessageRateThreshold: Double = 45
  /// Hard cap on how many messages a single coalesced flush will append while
  /// shedding is active. Anything beyond this in one tick is dropped from the
  /// front of the burst — those oldest lines would be trimmed off the buffer cap
  /// within ~1s of a raid anyway.
  let maxMessagesPerFlushUnderLoad = 24

  /// Coalesces the emote + cheermote catalog loads so the visible buffer is
  /// re-tokenized once (off the main actor) instead of twice on main.
  var retokenizeCoalesceTask: Task<Void, Never>?

  /// One-time registration guard for the process memory-pressure observer that
  /// clears the chat line caches.
  private static var memoryPressureSource: DispatchSourceMemoryPressure?

  /// App-lifecycle observers, registered while connected so a trip out of the
  /// app can rebuild the sockets on return. See `handleWillEnterForeground()`.
  private var lifecycleObservers: [NSObjectProtocol] = []
  /// When the app last entered the background, or `nil` while it's in the
  /// foreground. Used to measure how long we were away.
  private var backgroundedAt: Date?
  /// Trips shorter than this are treated as a blip (the sockets almost certainly
  /// survived); anything longer is assumed to have outlived them.
  private let staleAfterBackgroundSeconds: Double = 1.5

  func configureExperimentalYouTubeMerge(enabled: Bool, channelOrURL: String) {
    let target = channelOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard enabled != youtubeMergeEnabled || target != youtubeChannelOrURL
      || (enabled && youtubeReceiveTask == nil) else { return }
    youtubeMergeEnabled = enabled
    youtubeChannelOrURL = target
    restartYouTubeLoopIfNeeded()
  }

  func startEmoteCatalogLoading(
    for channel: String, catalog: EmoteCatalogService = .shared,
    wait: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(60)) }
  ) {
    emoteCatalogTask?.cancel()
    isLoadingEmoteCatalog = true
    let session = sessionID
    emoteCatalogTask = Task { [weak self] in
      while !Task.isCancelled {
        self?.isLoadingEmoteCatalog = true
        let result = await catalog.snapshot(for: channel, refreshChannelEmotes: true)
        guard !Task.isCancelled, let self, self.sessionID == session else { return }
        self.isLoadingEmoteCatalog = false
        self.emoteCatalogNeedsRetry = result.needsRetry
        // Keep known emotes during a provider outage; a complete refresh also
        // removes aliases that the channel no longer has enabled.
        let urls = result.needsRetry
          ? self.emoteURLs.merging(result.urls) { _, new in new } : result.urls
        if urls != self.emoteURLs {
          self.emoteURLs = urls
          self.requestRetokenize()
        }
        do { try await wait() }
        catch { return }
      }
    }
  }

  func configureExperimentalKickMerge(enabled: Bool, channelOrURL: String) {
    let enabled = enabled && StreamPlatformPreferences.shared.selection.includesKick
    let target = channelOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard enabled != kickMergeEnabled || target != kickChannelOrURL
      || (enabled && kickReceiveTask == nil) else { return }
    if target != kickChannelOrURL || !enabled {
      kickHistoryTask?.cancel()
      kickHistoryTask = nil
    }
    kickMergeEnabled = enabled
    kickChannelOrURL = target
    restartKickLoopIfNeeded()
  }

  /// Configure stream-sync chat delay. When `enabled` and `delaySeconds` is
  /// meaningful, incoming messages are held back so chat lines up with the
  /// delayed video. Disabling (or a negligible delay) flushes any held
  /// messages immediately so nothing is lost.
  func configureChatSync(enabled: Bool, delaySeconds: Double) {
    let clamped = max(0, delaySeconds)
    let shouldHold = enabled && clamped >= chatSyncMinDelaySeconds
    let changedDelay = chatSyncEnabled && clamped != chatSyncDelaySeconds

    chatSyncDelaySeconds = clamped

    if shouldHold {
      chatSyncEnabled = true
      if changedDelay { retimePendingSyncDelay() }
    } else if chatSyncEnabled || !syncBuffer.isEmpty {
      chatSyncEnabled = false
      flushSyncBuffer()
    }
  }

  func applyReadabilitySettings(
    mode: ChatReadabilityMode,
    smartFilteringEnabled: Bool,
    collapseRepeatsEnabled: Bool
  ) {
    _ = mode
    _ = smartFilteringEnabled
    _ = collapseRepeatsEnabled
    // This streamlined chat path currently renders messages directly.
    // Keep compatibility with existing settings UI while preserving behavior.
  }

  /// Connect and join `channel` (case-insensitive). Replaces any existing connection.
  func connect(to channel: String) {
    disconnect()
    startTwitchTransport(to: channel)
    restartYouTubeLoopIfNeeded()
    restartKickLoopIfNeeded()
  }

  func configureCreator(twitch: String?, kick: String?, youtube: String?,
                        kickEnabled: Bool = true, youtubeEnabled: Bool = true) {
    let twitch = StreamPlatformPreferences.shared.selection.includesTwitch ? twitch?.lowercased() : nil
    if channel != nil, channel != twitch { disconnect() }
    if let twitch, channel != twitch { startTwitchTransport(to: twitch) }
    installLifecycleObservers()
    configureExperimentalKickMerge(enabled: kickEnabled && kick != nil, channelOrURL: kick ?? "")
    configureExperimentalYouTubeMerge(enabled: youtubeEnabled && youtube != nil, channelOrURL: youtube ?? "")
  }

  private func startTwitchTransport(to channel: String) {
    let normalized = channel.lowercased()
    self.channel = normalized
    hasSentJoin = false
    hasCapAck = false
    emoteURLs = [:]
    badgeURLs = [:]
    cheermotes = []
    connection.resetBackoff()
    ircReconnectCount = 0
    ircLastRecoveryReason = nil
    let session = sessionID

    // Channel change: drop the freshly-irrelevant ingest snapshot and clear the
    // process-global chat line caches so a new channel doesn't render against the
    // previous channel's colors/segments and the caches don't accumulate.
    Task { [ingestPipeline] in await ingestPipeline.updateSnapshot(.empty) }
    ChatService.clearLineCaches()
    ChatService.installMemoryPressureObserverIfNeeded()

    openIRCConnection()
    twitchHistoryTask = loadJoinHistory(.twitch(normalized))
    installLifecycleObservers()

    startEmoteCatalogLoading(for: normalized)

    Task { [weak self] in
      guard let self else { return }
      let catalog = await BadgeCatalogService.shared.catalog(for: normalized)
      guard self.sessionID == session else { return }
      self.badgeURLs = catalog
    }

    Task { [weak self] in
      guard let self else { return }
      let catalog = await CheermoteCatalogService.shared.catalog(for: normalized)
      guard self.sessionID == session else { return }
      self.cheermotes = catalog
      self.requestRetokenize()
    }

    receiveTask = Task { [weak self] in await self?.receiveLoop() }
  }

  /// Tear down the connection and clear the buffer.
  func disconnect() {
    sessionID = UUID()
    twitchHistoryTask?.cancel()
    twitchHistoryTask = nil
    twitchHistoryIDs.removeAll()
    kickHistoryTask?.cancel()
    kickHistoryTask = nil
    communityGiftBatches.removeAll()
    communityGiftBatchOrder.removeAll()
    emoteCatalogTask?.cancel()
    emoteCatalogTask = nil
    emoteCatalogNeedsRetry = false
    isLoadingEmoteCatalog = false
    ircTransportID = UUID()
    ircHealthTask?.cancel()
    ircHealthTask = nil
    ircHealth = nil
    ircFailurePending = false
    removeLifecycleObservers()
    receiveTask?.cancel()
    receiveTask = nil
    connection.cancel()
    stopYouTubeLoop(clearStatus: true)
    stopKickLoop(clearStatus: true)
    isConnected = false
    pendingRaid = nil
    messages.removeAll()
    pendingAppends.removeAll()
    appendFlushScheduled = false
    lastAppendFlushAt = .distantPast
    smoothedMessageRate = 0
    retokenizeCoalesceTask?.cancel()
    retokenizeCoalesceTask = nil
    syncDrainTask?.cancel()
    syncDrainTask = nil
    syncDrainDeadline = nil
    syncBuffer.removeAll()
    pendingSyncMessageCount = 0
    emoteURLs.removeAll()
    badgeURLs.removeAll()
    cheermotes.removeAll()
    youtubeSeenMessageIDs.removeAll()
    youtubeSeenMessageOrder.removeAll()
    kickSeenMessageIDs.removeAll()
    kickSeenMessageOrder.removeAll()
    channel = nil
    hasSentJoin = false
    hasCapAck = false
  }

  // MARK: - App lifecycle

  /// Watch the app lifecycle so a trip out of the app can rebuild the sockets on
  /// return. Registered with the connection and torn down with it, so a
  /// disconnected service holds no observers.
  private func installLifecycleObservers() {
    guard lifecycleObservers.isEmpty else { return }
    let center = NotificationCenter.default
    lifecycleObservers = [
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.backgroundedAt = Date()
          self?.ircHealthTask?.cancel()
          self?.ircHealthTask = nil
        }
      },
      center.addObserver(
        forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleWillEnterForeground() }
      },
    ]
  }

  private func removeLifecycleObservers() {
    for observer in lifecycleObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    lifecycleObservers.removeAll()
    backgroundedAt = nil
  }

  /// Rebuild every chat transport when the app returns from the background.
  ///
  /// tvOS suspends the app moments after you leave it, and the chat sockets
  /// don't survive that. Usually the receive loop sees the failure and
  /// auto-reconnects; but sometimes the socket comes back nominally open, never
  /// delivers another frame, and `receive()` simply never returns — there is no
  /// error to recover from, so chat sits frozen for the rest of the session.
  /// That's the intermittent "chat stops after leaving and coming back". Rather
  /// than guess which of the two happened, rebuild the transports on every real
  /// trip away: a fresh anonymous IRC connect costs about a second and is the
  /// only way to be sure a zombie socket can't strand us.
  private func handleWillEnterForeground() {
    guard let leftAt = backgroundedAt else { return }
    backgroundedAt = nil
    restartSyncDrain()
    guard Date().timeIntervalSince(leftAt) >= staleAfterBackgroundSeconds else {
      if let socket = connection.currentTask { startIRCHealthWatchdog(socket: socket) }
      return
    }
    reconnectTransports()
  }

  /// Drop and rebuild the live transports, preserving everything the panel is
  /// already showing: the message buffer, the emote/badge catalogs, and the
  /// seen-ID sets (so a re-bootstrapped YouTube/Kick feed doesn't re-deliver
  /// lines that are already on screen).
  private func reconnectTransports() {
    if channel != nil {
      receiveTask?.cancel()
      receiveTask = nil
      connection.cancel()
      connection.resetBackoff()
      isConnected = false
      ircReconnectCount += 1
      ircLastRecoveryReason = "foreground"
      openIRCConnection()
      receiveTask = Task { [weak self] in await self?.receiveLoop() }
    }

    // The merge paths ride their own transports (Kick's Pusher socket, YouTube's
    // poll loop) and are just as dead after a suspend, so restart them too.
    restartYouTubeLoopIfNeeded()
    restartKickLoopIfNeeded()
  }

  // MARK: - Chat line cache lifecycle

  /// Clears the process-global chat line caches (precomputed segments, resolved
  /// name colors, mention-highlight results, and the light-surface memo). Called
  /// on channel change and on memory pressure so a long session across many
  /// channels never renders against a previous channel's cached state and the
  /// bounded caches don't sit full of dead entries.
  static func clearLineCaches() {
    RichChatLineView.clearSegmentCache()
    #if os(tvOS)
    ChatView.clearLineCaches()
    #endif
  }

  /// Registers a single process-wide memory-pressure observer that drops the
  /// chat line caches under warning/critical pressure. Idempotent.
  static func installMemoryPressureObserverIfNeeded() {
    guard memoryPressureSource == nil else { return }
    let source = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: .main)
    source.setEventHandler {
      MainActor.assumeIsolated { ChatService.clearLineCaches() }
    }
    source.resume()
    memoryPressureSource = source
  }
}
