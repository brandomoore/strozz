import SwiftUI
import CloudKit

struct HomeView: View {
  let deepLinkRouter: DeepLinkRouter

  private var focusVerticalInset: CGFloat { CardMetrics.cardInset }
  private var focusHorizontalInset: CGFloat { CardMetrics.cardInset }
  private var cardCornerRadius: CGFloat { CardMetrics.cardCornerRadius }
  private var mediaCornerRadius: CGFloat { CardMetrics.mediaCornerRadius }
  private let autoRefreshStaleInterval: TimeInterval = 5 * 60
  /// How long Home must sit completely untouched — no focus movement, nothing
  /// presented — before it refreshes itself. Deliberately much longer than
  /// `autoRefreshStaleInterval` so browsing is never interrupted; the staleness
  /// window then caps how often the idle refresh actually hits the network.
  private let idleAutoRefreshDelay: TimeInterval = 10 * 60
  /// How often the idle watchdog wakes to evaluate those conditions. Cheap (a
  /// few comparisons); the real cadence comes from the two intervals above.
  private let idleAutoRefreshTick: Duration = .seconds(60)

  @State private var selectedSidebarTab: SidebarTab = {
    #if DEBUG && targetEnvironment(simulator)
    if ProcessInfo.processInfo.environment["STROZZ_BROWSE_UI_FIXTURE"] == "1" { return .browse }
    #endif
    return .home
  }()

  /// App-level composition root: the long-lived, app-global services. Owned by
  /// `AppEnvironment` (instantiated once in `StrozzApp`) and injected here via
  /// `.environment(_:)`, so HomeView is no longer the de-facto composition root.
  @Environment(AppEnvironment.self) private var environment

  // Thin forwarding accessors so the rest of HomeView keeps reading these
  // services by their familiar names while ownership lives in `environment`.
  private var auth: TwitchAuthSession { environment.auth }
  private var follows: FollowedChannelsService { environment.follows }
  private var recommendations: RecommendationsService { environment.recommendations }
  private var kick: KickDiscoveryService { environment.kickDiscovery }
  private var personalized: PersonalizedRecommendationsService { environment.personalized }
  private var watchHistory: WatchHistoryService { environment.watchHistory }
  private var feedback: RecommendationFeedbackService { environment.feedback }
  private var affinity: StreamerAffinityService { environment.affinity }
  private var themeManager: ThemeManager { environment.themeManager }
  private var goLive: GoLiveWatcher { environment.goLive }
  private var goLiveSettings: GoLiveNotificationSettings { environment.goLiveSettings }
  @State private var selectedChannel: FollowedChannel?
  @State private var previews = CardPreviewRegistry()
  @AppStorage(PersistenceKey.previewAudio) private var previewAudio = true
  @State private var openingPreview: OpeningPreview?
  @State private var playerReturnFocus: String?

  private var cardSelection: Binding<FollowedChannel?> {
    Binding(get: { selectedChannel }, set: { channel in
      guard let channel else { selectedChannel = nil; return }
      openCard(channel)
    })
  }

  private func openCard(_ channel: FollowedChannel, returnFocus: String? = nil) {
    guard selectedChannel == nil else { return }
    playerReturnFocus = returnFocus
    let preview = previews.claim(channel.channelKey)
    var transaction = Transaction()
    transaction.disablesAnimations = preview != nil
    withTransaction(transaction) {
      openingPreview = preview
      selectedChannel = channel
    }
  }
  @State private var channelPageTarget: ChannelPageTarget?
  @State private var pendingWatchChannel: FollowedChannel?
  @State private var multiview = MultiviewLineup()
  @State private var pendingMultiviewStart = false
  #if DEBUG && targetEnvironment(simulator)
  @State private var didLaunchMultiviewUITest = false
  #endif
  /// Categories opened from the Home tab are pushed one level deep here, so the
  /// category view is genuinely L2 of Home rather than a tab switch into Browse.
  @State private var homePath: [TwitchCategory] = []
  @State private var showingFollowingDirectory = false
  @State private var firstFocusRequested = false
  @State private var showSignIn = false
  @State private var showGoLiveSetup = false
  @State private var youtubePlayback: YouTubePlaybackTarget?
  @State private var refreshToast: RefreshToastState?
  /// When the viewer last did anything on Home (moved focus, switched tabs,
  /// opened or closed a cover). Drives the idle auto-refresh so the rails never
  /// change under someone who is actually navigating. Held as a reference so
  /// recording an interaction — which happens on every focus move — mutates it
  /// without invalidating the view; only the idle watchdog reads it, never
  /// `body`.
  @State private var interactionClock = InteractionClock()
  /// Serializes the rail refresh chain across all of its entry points. Also a
  /// reference so tracking the in-flight chain never invalidates the view.
  @State private var homeRefresh = HomeRefreshCoordinator()
  @State private var playbackReturnRefresh = PlaybackReturnRefreshCoordinator()
  @State private var kickRefreshRevision = 0
  @State private var personalizedWaitingForRoster = false
  /// Mirrors `scenePhase` into `@State` so the long-lived idle watchdog reads a
  /// current value: its captured view copy can hold a stale `@Environment`.
  @State private var isForeground = true
  /// "Top streams" — the most-viewed live channels (after the language filter),
  /// in viewer-count order, with only "Not interested" channels removed. Cached
  /// here and recomputed only when the source list or block list changes, so we
  /// don't rebuild the filter on every HomeView body pass (focus changes,
  /// scrolling, animations).
  @State private var topStreams: [FollowedChannel] = []

  @AppStorage(StreamCardSize.storageKey) private var streamCardSizeRaw = StreamCardSize.fallback.rawValue
  @AppStorage(RecommendationPreferences.enabledDefaultsKey) private var personalizedEnabled = true
  @AppStorage(StreamLanguagePreference.storageKey) private var streamLanguage = StreamLanguagePreference.deviceDefault()

  @Environment(\.colorScheme) private var systemColorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.glassDisabled) private var glassDisabled
  @Environment(\.scenePhase) private var scenePhase
  @FocusState private var focusedItemID: String?

  private let firstLaunchSignInPromptKey = "hasPromptedFirstLaunchSignIn"

  private var resolvedPalette: ThemePalette {
    themeManager.theme.palette(systemColorScheme: systemColorScheme)
  }

  private var streamCardSize: StreamCardSize {
    StreamCardSize.resolve(streamCardSizeRaw)
  }

  enum SidebarTab: String, CaseIterable, Identifiable {
    case home = "Home"
    case browse = "Browse"
    case search = "Search"
    case settings = "Settings"

    var id: String { rawValue }

    var glyph: Glyph {
      switch self {
      case .home: return .home
      case .browse: return .layoutGrid
      case .search: return .search
      case .settings: return .settings
      }
    }

    /// Asset-catalog name for the vendored Tabler template image, so tab items
    /// use the same icon library as the rest of the app.
    var tablerImageName: String { "tb-\(glyph.rawValue)" }
  }

  var body: some View {
    ZStack {
      homeContent
        .environment(\.cardPreviews, previews)
        .environment(\.previewAudioEnabled, previewAudio && !isPresentingCover)
        .environment(\.streamPreviewsEnabled, !isPresentingPlayer && isForeground)
        .environment(\.liveThumbnailRefreshEnabled, !isPresentingPlayer)
        .opacity(multiview.isShowingPlayback ? 0 : 1)
        .disabled(multiview.isShowingPlayback)
        .accessibilityHidden(multiview.isShowingPlayback)
      if let controller = multiview.controller {
        MultiviewPlayerView(channels: [], availableChannels: [], auth: auth, goLive: goLive,
          onWatch: { watchHistory.record($0) }, controller: controller)
          .opacity(multiview.isShowingPlayback ? 1 : 0)
          .disabled(!multiview.isShowingPlayback)
          .accessibilityHidden(!multiview.isShowingPlayback)
          .environment(\.themePalette, resolvedPalette)
          .preferredColorScheme(themeManager.theme.preferredColorScheme)
      }
    }
      .environment(\.multiviewLineup, multiview)
      .background(MultiviewRemoteShortcut(lineup: multiview, palette: resolvedPalette,
        glassDisabled: glassDisabled))
      .onChange(of: multiview.playbackRequest) { _, _ in
        pendingMultiviewStart = true
        if selectedChannel != nil { selectedChannel = nil }
        else if channelPageTarget != nil { channelPageTarget = nil }
        else if youtubePlayback != nil { youtubePlayback = nil }
        else { startPendingMultiview() }
      }
      .onChange(of: multiview.isShowingPlayback) { _, showing in
        if !showing { handlePlayerDismissal() }
      }
      .task(id: multiview.isShowingPlayback || !isForeground) {
        guard !multiview.isShowingPlayback, isForeground else { return }
        while !Task.isCancelled {
          await multiview.refreshStatuses()
          do { try await Task.sleep(for: .seconds(15)) } catch { return }
        }
      }
      .task(id: multiview.nextExpiry) {
        guard let deadline = multiview.nextExpiry else { return }
        do { try await ContinuousClock().sleep(until: deadline) } catch { return }
        multiview.expire()
      }
      .alert("Multiview", isPresented: Binding(
        get: { multiview.notice != nil }, set: { if !$0 { multiview.notice = nil } }
      )) {
        Button("OK", role: .cancel) { multiview.notice = nil }
      } message: { Text(multiview.notice ?? "") }
      .task(id: isForeground && !isPresentingPlayer, priority: .utility) {
        if isForeground && !isPresentingPlayer { await environment.cardViewers.refreshCatalogWhileActive() }
      }
      .task(id: isForeground && !isPresentingPlayer && StreamPlatformPreferences.shared.selection.includesKick) {
        guard isForeground, !isPresentingPlayer, StreamPlatformPreferences.shared.selection.includesKick else { return }
        while !Task.isCancelled {
          await environment.kickFollows.synchronize()
          do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
      }
      .task(id: KickRefreshSignature(
        isBrowsing: isForeground && !isPresentingPlayer, revision: kickRefreshRevision,
        importedAt: environment.kickFollows.document?.importedAt
      )) {
        guard isForeground, !isPresentingPlayer else { return }
        var force = true
        while !Task.isCancelled {
          kick.applyRoster()
          if force || kick.lastUpdatedAt == nil || canIdleAutoRefresh {
            await kick.refresh(twitch: follows.channels + recommendations.channels, force: force)
          }
          force = false
          do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
        environment.kickFollows.accountChanged()
        kick.accountChanged()
        Task { await environment.kickFollows.synchronize() }
      }
      .onChange(of: environment.kickFollows.document) { _, _ in kick.applyRoster() }
      .onChange(of: kick.directory) { _, _ in recomputeTopStreams() }
      .onChange(of: kick.links) { _, _ in recomputeTopStreams() }
      .onChange(of: kick.recommended) { _, _ in recomputeTopStreams() }
      .onChange(of: kick.lastUpdatedAt) { _, _ in publishTopShelfSnapshot() }
      .onChange(of: followingInitiallyLoading) { _, loading in
        if !loading, personalizedWaitingForRoster,
           !follows.isRefreshing || !followingRowChannels.isEmpty || !watchHistory.entries.isEmpty {
          personalizedWaitingForRoster = false
          Task { await refreshPersonalizedIfNeeded(force: true) }
        }
      }
      .onChange(of: homeStreamsInitiallyLoading) { _, loading in
        if !loading { requestFocusIfPossible(force: false) }
      }
  }

  private var homeContent: some View {
    TabView(selection: $selectedSidebarTab) {
      tabContainer {
        NavigationStack(path: $homePath) {
          homeTab
            .navigationDestination(for: TwitchCategory.self) { category in
              CategoryStreamsView(
                category: category,
                selectedChannel: cardSelection,
                channelPageTarget: $channelPageTarget
              )
            }
            .navigationDestination(isPresented: $showingFollowingDirectory) {
              FollowingDirectoryView(
                selectedChannel: cardSelection,
                channelPageTarget: $channelPageTarget
              )
              .environment(environment)
            }
        }
      }
        .tag(SidebarTab.home)
        .tabItem {
          Label(SidebarTab.home.rawValue, image: SidebarTab.home.tablerImageName)
        }

      tabContainer {
        BrowseView(
          selectedChannel: cardSelection,
          channelPageTarget: $channelPageTarget
        )
      }
      .tag(SidebarTab.browse)
      .tabItem {
        Label(SidebarTab.browse.rawValue, image: SidebarTab.browse.tablerImageName)
      }

      tabContainer {
        SearchView(
          selectedChannel: cardSelection,
          channelPageTarget: $channelPageTarget
        )
      }
      .tag(SidebarTab.search)
      .tabItem {
        Label(SidebarTab.search.rawValue, image: SidebarTab.search.tablerImageName)
      }

      tabContainer {
        SettingsView(
          onRequestSignIn: { showSignIn = true },
          onClearWatchHistory: {
            watchHistory.clear()
            Task { await refreshPersonalizedIfNeeded(force: true) }
          },
          onResetNotInterested: {
            feedback.clear()
            recomputeTopStreams()
            Task { await refreshPersonalizedIfNeeded(force: true) }
          },
          onAccountChanged: {
            Task {
              await follows.refresh(using: auth)
              publishTopShelfSnapshot()
              requestFocusIfPossible(force: true)
            }
          },
          onRepublishTopShelf: { publishTopShelfSnapshot() }
        )
      }
      .tag(SidebarTab.settings)
      .tabItem {
        Label(SidebarTab.settings.rawValue, image: SidebarTab.settings.tablerImageName)
      }
    }
    .tabViewStyle(.automatic)
    .environment(playbackReturnRefresh)
    .background(AppBackground(palette: resolvedPalette))
    .environment(\.themePalette, resolvedPalette)
    .preferredColorScheme(themeManager.theme.preferredColorScheme)
    .overlay(alignment: .top) {
      if let refreshToast {
        RefreshToastView(state: refreshToast)
          .padding(.top, 48)
          .transition(.motionAware(.move(edge: .top).combined(with: .opacity), reduceMotion: reduceMotion))
      }
    }
    .overlay(alignment: .topTrailing) {
      if let event = goLive.pending {
        GoLiveToastView(
          event: event,
          onWatch: { watchGoLive() }
        )
        .padding(.top, 48)
        .padding(.trailing, 48)
        .transition(.motionAware(.move(edge: .top).combined(with: .opacity), reduceMotion: reduceMotion))
      }
    }
    .animation(.motionAware(.easeOut(duration: 0.25), reduceMotion: reduceMotion), value: goLive.pending)
    #if DEBUG && targetEnvironment(simulator)
    .task {
      guard let login = ProcessInfo.processInfo.environment["STROZZ_PLAYER_UI_CHANNEL"],
        !login.isEmpty, login.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
      else { return }
      openDeepLinkedChannelIfNeeded(login)
    }
    .task {
      guard !didLaunchMultiviewUITest,
        let input = ProcessInfo.processInfo.environment["STROZZ_MULTIVIEW_UI_CHANNELS"] else { return }
      let names = input.split(separator: ",").map(String.init)
      guard (2...4).contains(names.count),
        names.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") } })
      else { return }
      didLaunchMultiviewUITest = true
      for name in names {
        multiview.toggle(FollowedChannel(id: name, login: name, displayName: name, title: "", gameName: "",
          viewerCount: nil, thumbnailURL: nil, profileImageURL: nil, isLive: true))
      }
      multiview.startPlayback()
    }
    #endif
    .task {
      guard !homeRefresh.hasCompletedInitialLoad else { return }
      await homeRefresh.start(
        account: { HomeAccountIdentity(auth) },
        restore: {
          // tvOS can mount Home before activation, when account sync would
          // skip restoration and leave the first Following roster empty.
          if !auth.renewalExecution.canStart {
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
              if auth.renewalExecution.canStart { break }
            }
          }
          guard !Task.isCancelled else { return }
          await environment.accountSync.start(auth: auth, rewards: environment.watchRewards)
          guard !Task.isCancelled else { return }
          goLive.start(using: auth)
          promptFirstLaunchSignInIfNeeded()
        },
        load: { await refreshHomeSections(force: true) })
      guard !Task.isCancelled else { return }
      if !firstFocusRequested { requestFocusIfPossible(force: true) }
      openDeepLinkedChannelIfNeeded(deepLinkRouter.pendingChannelLogin)
      promptGoLiveSetupIfNeeded()
    }
    .task {
      await runIdleAutoRefreshLoop()
    }
    .onChange(of: scenePhase) { _, phase in
      isForeground = phase == .active
      guard phase == .active, homeRefresh.hasCompletedInitialLoad else { return }
      Task {
        await environment.accountSync.synchronize()
        await auth.validateSessionIfNeeded()
        // Account recovery must finish before an expired Following request can
        // attempt renewal. A failed refresh is retryable, not five-minute fresh data.
        guard isForeground, !Task.isCancelled else { return }
        promptGoLiveSetupIfNeeded()
        await refreshHomeSections(force: false)
      }
    }
    // Reading the shared focus ID here invalidates every rail on each remote press.
    .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { _ in
      interactionClock.lastInteractionAt = Date()
    }
    .onChange(of: interactionSignature) { _, _ in
      interactionClock.lastInteractionAt = Date()
    }
    .onChange(of: follows.channels) { _, _ in
      requestFocusIfPossible(force: false)
    }
    .onChange(of: recommendations.lastUpdatedAt) { _, _ in
      personalized.updateDiscovery(recommendations.communityCandidates)
    }
    .onChange(of: recommendations.channels) { _, _ in
      recomputeTopStreams()
    }
    .onChange(of: HomeAccountIdentity(auth)) { _, _ in
      follows.accountChanged(using: auth)
      guard homeRefresh.hasCompletedInitialLoad else { return }
      // Re-seed the go-live baseline against the new account's follows.
      goLive.start(using: auth)
      Task {
        await homeRefresh.accountChanged {
          await runHomeRefreshChain(force: true)
        }
        requestFocusIfPossible(force: true)
      }
    }
    .onChange(of: auth.accessToken) { _, _ in
      guard homeRefresh.hasCompletedInitialLoad, auth.isAuthenticated,
            follows.errorMessage != nil || follows.isUsingDemoData else { return }
      Task { await refreshHomeSections(force: true) }
    }
    .onChange(of: selectedSidebarTab) { _, tab in
      guard tab == .home, homeRefresh.hasCompletedInitialLoad else { return }
      promptGoLiveSetupIfNeeded()
      Task {
        await refreshHomeSections(force: false)
      }
    }
    .onChange(of: homePath) { previous, current in
      if current.count < previous.count { handlePlayerDismissal() }
      promptGoLiveSetupIfNeeded()
    }
    .onChange(of: showingFollowingDirectory) { _, showing in
      if !showing { handlePlayerDismissal() }
      promptGoLiveSetupIfNeeded()
    }
    .onChange(of: deepLinkRouter.pendingChannelLogin) { _, login in
      openDeepLinkedChannelIfNeeded(login)
    }
    .onChange(of: isPresentingPlayer) { _, isPlaying in
      if isPlaying { playbackReturnRefresh.cancelRefresh() }
    }
    .onChange(of: personalizedEnabled) { _, _ in
      Task { await refreshPersonalizedIfNeeded(force: true) }
    }
    .onChange(of: streamLanguage) { _, _ in
      Task {
        await recommendations.refresh()
        publishTopShelfSnapshot()
        await refreshPersonalizedIfNeeded(force: true)
      }
    }
    .onChange(of: StreamPlatformPreferences.shared.selection) { _, selection in
      homePath = []
      multiview.platformsChanged()
      topStreams = selection.filter(topStreams)
      kick.accountChanged()
      if !selection.includesTwitch {
        showSignIn = false
        showGoLiveSetup = false
      }
      goLive.start(using: auth)
      publishTopShelfSnapshot()
      Task { await refreshHomeSections(force: true) }
    }
    .fullScreenCover(item: $selectedChannel, onDismiss: {
      openingPreview?.finish()
      openingPreview = nil
      handlePlayerDismissal()
      startPendingMultiview()
      restorePlayerFocus()
    }) { channel in
      PlayerView(channel: channel.login, auth: auth, goLive: goLive, posterURL: channel.thumbnailURL,
        openingPreview: openingPreview,
        initialPlatform: channel.platform, onQualifiedWatch: { watchHistory.record(channel) })
        .environment(\.cardPreviews, previews)
        .environment(\.themePalette, resolvedPalette)
    }
    .fullScreenCover(item: $channelPageTarget, onDismiss: {
      if pendingWatchChannel == nil { handlePlayerDismissal() }
      presentPendingWatchIfNeeded()
      promptGoLiveSetupIfNeeded()
      startPendingMultiview()
    }) { target in
      ChannelPageView(
        target: target,
        onWatchChannel: { channel in
          pendingWatchChannel = channel
          channelPageTarget = nil
        }
      )
      .environment(\.themePalette, resolvedPalette)
      .preferredColorScheme(themeManager.theme.preferredColorScheme)
    }
    .fullScreenCover(isPresented: $showSignIn, onDismiss: { promptGoLiveSetupIfNeeded() }) {
      SignInView(auth: auth) {
        Task {
          await follows.refresh(using: auth)
          publishTopShelfSnapshot()
          requestFocusIfPossible(force: true)
        }
      }
      .environment(\.themePalette, resolvedPalette)
      .preferredColorScheme(themeManager.theme.preferredColorScheme)
    }
    .fullScreenCover(item: $youtubePlayback, onDismiss: {
      handlePlayerDismissal()
      startPendingMultiview()
    }) { target in
      YouTubeLivePlayerView(videoID: target.videoID, title: target.title)
        .environment(\.themePalette, resolvedPalette)
        .preferredColorScheme(themeManager.theme.preferredColorScheme)
    }
    .fullScreenCover(isPresented: $showGoLiveSetup) {
      GoLiveAlertsSetupView(follows: follows, settings: goLiveSettings, auth: auth)
        .environment(\.themePalette, resolvedPalette)
        .preferredColorScheme(themeManager.theme.preferredColorScheme)
    }
  }

  @ViewBuilder
  private func tabContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    ZStack {
      TabBackground(palette: resolvedPalette)

      content()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  private func startPendingMultiview() {
    guard pendingMultiviewStart, selectedChannel == nil, channelPageTarget == nil,
      youtubePlayback == nil else { return }
    pendingMultiviewStart = false
    multiview.startPlayback()
  }

  /// Shared rail layout constants handed to each extracted Home section so they
  /// build the same card layout HomeView used inline.
  private var railStyle: HomeRailStyle {
    HomeRailStyle(
      focusHorizontalInset: focusHorizontalInset,
      focusVerticalInset: focusVerticalInset,
      cardCornerRadius: cardCornerRadius,
      mediaCornerRadius: mediaCornerRadius
    )
  }

  private var homeTab: some View {
    GeometryReader { proxy in
      let rail = channelRailMetrics(
        for: proxy.size.width,
        trailingSafeArea: proxy.safeAreaInsets.trailing
      )
      let viewport = proxy.frame(in: .global).insetBy(
        dx: -max(proxy.safeAreaInsets.leading, proxy.safeAreaInsets.trailing), dy: 0)

      ScrollView(.vertical, showsIndicators: false) {
        LazyVStack(alignment: .leading, spacing: 72) {
          HomeFollowingSection(
            channels: homeStreamsInitiallyLoading ? [] : followingRowChannels,
            rail: rail,
            style: railStyle,
            isLoading: homeStreamsInitiallyLoading || follows.isLoading,
            isRestoringAccount: StreamPlatformPreferences.shared.selection.includesTwitch
              && environment.accountSync.isRestoringAccount && !kick.isConnected,
            isUsingDemoData: follows.isUsingDemoData && !kick.isConnected,
            errorMessage: StreamPlatformPreferences.shared.selection.includesTwitch
              && (auth.isAuthenticated || !kick.isConnected) ? follows.errorMessage : nil,
            onSignIn: StreamPlatformPreferences.shared.selection.includesTwitch
              && environment.accountSync.needsRenewalSignIn ? { showSignIn = true } : nil,
            showingFollowingDirectory: $showingFollowingDirectory,
            onRefresh: { performManualRefresh() },
            onWatch: { openFollowingChannel($0) },
            onGoToChannel: { channel in
              if isYouTubeOnly(channel) {
                playYouTube(channel)
              } else {
                channelPageTarget = ChannelPageTarget(channel: channel)
              }
            },
            focusedItemID: $focusedItemID
          )
          if let error = kick.errorMessage ?? environment.kickFollows.errorMessage,
            kick.isConnected {
            Text(error).font(.callout).foregroundStyle(.secondary)
          }
          HomeRecommendedForYouSection(
            personalizedEnabled: personalizedEnabled,
            waitingForRoster: homeStreamsInitiallyLoading,
            rail: rail,
            style: railStyle,
            onWatch: { openCard($0, returnFocus: "foryou-\($0.channelKey)") },
            onGoToChannel: { channelPageTarget = ChannelPageTarget(channel: $0) },
            onNotInterested: { markNotInterested($0) },
            focusedItemID: $focusedItemID
          )
          HomeTopStreamsSection(
            channels: homeStreamsInitiallyLoading ? [] : StreamPlatformPreferences.shared.selection.filter(topStreams),
            waitingForRoster: homeStreamsInitiallyLoading,
            rail: rail,
            style: railStyle,
            onWatch: { openCard($0, returnFocus: "topstreams-\($0.channelKey)") },
            onGoToChannel: { channelPageTarget = ChannelPageTarget(channel: $0) },
            onNotInterested: { markNotInterested($0) },
            focusedItemID: $focusedItemID
          )
          HomeRecommendedCategoriesSection(
            rail: rail,
            style: railStyle,
            homePath: $homePath,
            focusedItemID: $focusedItemID
          )
          if StreamPlatformPreferences.shared.selection.includesTwitch {
            HomeAuthBanner(isAuthenticated: auth.isAuthenticated,
              isRestoringAccount: environment.accountSync.isRestoringAccount,
              onSignIn: { showSignIn = true })
          }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, AppLayout.horizontalPadding)
        .padding(.top, 32)
        .padding(.bottom, 12)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .scrollClipDisabled()
      .environment(\.liveThumbnailViewport, viewport)
    }
  }

  // MARK: - Following playback

  private var followingInitiallyLoading: Bool {
    kick.awaitingInitialRoster || (StreamPlatformPreferences.shared.selection.includesTwitch
      && (auth.isAuthenticated || !kick.isConnected || environment.accountSync.isRestoringAccount)
      && !follows.hasLoadedLiveRoster)
  }

  private var homeStreamsInitiallyLoading: Bool {
    followingInitiallyLoading || !recommendations.hasLoadedStreams
      || (personalizedEnabled && personalized.lastUpdatedAt == nil)
  }

  private var followingRowChannels: [FollowedChannel] {
    guard !followingInitiallyLoading else { return [] }
    return kick.mergedFollowing(
      follows.isUsingDemoData && kick.isConnected ? [] : follows.channels, liveOnly: true)
  }

  /// A merged card that should play via YouTube (no Twitch equivalent).
  private func isYouTubeOnly(_ channel: FollowedChannel) -> Bool {
    channel.id.hasPrefix("yt-")
  }

  private func openFollowingChannel(_ channel: FollowedChannel) {
    if isYouTubeOnly(channel) {
      playYouTube(channel)
    } else {
      openCard(channel, returnFocus: HomeFollowingFocus.card(channel.channelKey))
    }
  }

  private func playYouTube(_ channel: FollowedChannel) {
    guard let videoID = channel.youtube?.videoID else { return }
    youtubePlayback = YouTubePlaybackTarget(
      videoID: videoID,
      title: channel.displayName)
  }

  private func recomputeTopStreams() {
    let blocked = feedback.blockedLogins
    topStreams = kick.mergedRecommendations(recommendations.channels, blocked: blocked, includeNew: false)
  }

  private func channelRailMetrics(for availableWidth: CGFloat, trailingSafeArea: CGFloat = 0) -> ChannelRailMetrics {
    ChannelRailLayout.metrics(
      availableWidth: availableWidth,
      trailingSafeArea: trailingSafeArea,
      visibleCardCount: streamCardSize.visibleCardCount,
      contentHorizontalInset: CardMetrics.cardInset
    )
  }

  /// On the very first app launch (and only then), present the Twitch sign-in
  /// screen to a signed-out viewer. The flag is persisted so we never prompt
  /// again, even if they skip signing in (they can still sign in via Settings
  /// or the Home banner).
  private func promptFirstLaunchSignInIfNeeded() {
    guard StreamPlatformPreferences.shared.selection.includesTwitch else { return }
    let defaults = UserDefaults.standard
    guard environment.accountSync.hasCompletedInitialSync else { return }
    guard auth.isAuthenticated || environment.accountSync.shouldOfferInitialSignIn else { return }
    guard !defaults.bool(forKey: firstLaunchSignInPromptKey) else { return }
    defaults.set(true, forKey: firstLaunchSignInPromptKey)

    guard environment.accountSync.shouldOfferInitialSignIn else { return }
    showSignIn = true
  }

  private func promptGoLiveSetupIfNeeded() {
    guard StreamPlatformPreferences.shared.selection.includesTwitch,
      homeRefresh.hasCompletedInitialLoad, isForeground, auth.isAuthenticated,
      selectedSidebarTab == .home, homePath.isEmpty, !showingFollowingDirectory,
      !isPresentingCover, pendingWatchChannel == nil,
      deepLinkRouter.pendingChannelLogin == nil, !goLiveSettings.hasPrompted else { return }
    showGoLiveSetup = true
  }

  private func requestFocusIfPossible(force: Bool) {
    guard !homeStreamsInitiallyLoading, !isPresentingCover, selectedSidebarTab == .home else { return }
    if !force && (firstFocusRequested || focusedItemID != nil) { return }
    guard let first = followingRowChannels.first else { return }

    firstFocusRequested = true
    Task {
      try? await Task.sleep(for: .milliseconds(150))
      await MainActor.run {
        guard !isPresentingCover, selectedSidebarTab == .home else { return }
        focusedItemID = HomeFollowingFocus.card(first.channelKey)
      }
    }
  }

  private func restorePlayerFocus() {
    guard let target = playerReturnFocus else { return }
    playerReturnFocus = nil
    // Let the cover relinquish the focus environment before requesting the card.
    Task { @MainActor in
      await Task.yield()
      guard isForeground, !isPresentingCover, selectedSidebarTab == .home,
        homePath.isEmpty, !showingFollowingDirectory else { return }
      focusedItemID = target
    }
  }

  private func handlePlayerDismissal() {
    playbackReturnRefresh.playerDidDismiss {
      await refreshHomeSections(force: true)
    }
    promptGoLiveSetupIfNeeded()
  }

  /// Force-refreshes every Home rail and surfaces a brief toast so the viewer
  /// gets feedback that a refresh actually happened. Triggered by the header
  /// Refresh button. Ignores taps while a refresh is already running.
  private func performManualRefresh() {
    guard refreshToast == nil else { return }
    // Pressing an already-focused Refresh button doesn't move focus, so stamp
    // the idle clock here too — the viewer is plainly present.
    interactionClock.lastInteractionAt = Date()
    Task {
      withAnimation(.easeOut(duration: 0.25)) { refreshToast = .refreshing }
      await refreshHomeSections(force: true)
      guard !Task.isCancelled else { refreshToast = nil; return }
      let failed = follows.errorMessage != nil || recommendations.errorMessage != nil
        || (StreamPlatformPreferences.shared.selection.includesTwitch && environment.accountSync.needsRenewalSignIn)
      if !failed, focusedItemID == nil { requestFocusIfPossible(force: true) }
      withAnimation(.easeOut(duration: 0.25)) { refreshToast = .finished(hadError: failed) }
      try? await Task.sleep(for: .seconds(1.6))
      withAnimation(.easeOut(duration: 0.25)) { refreshToast = nil }
    }
  }

  private var isPresentingPlayer: Bool {
    selectedChannel != nil || multiview.isShowingPlayback || youtubePlayback != nil
  }

  private struct KickRefreshSignature: Equatable {
    let isBrowsing: Bool
    let revision: Int
    let importedAt: Date?
  }

  /// True while any full-screen cover is up (player, channel page, multiview,
  /// sign-in). The idle watchdog stays out of the way while one is presented,
  /// and dismissing one counts as an interaction.
  private var isPresentingCover: Bool {
    isPresentingPlayer || channelPageTarget != nil || showSignIn
      || showGoLiveSetup || multiview.isOpeningPlayback
  }

  /// Navigation outside the rails also resets the idle clock.
  /// A small `Equatable` value rather than a joined string: this is evaluated on
  /// every body pass, so it must not allocate.
  private struct InteractionSignature: Equatable {
    let tab: SidebarTab
    let depth: Int
    let presentingCover: Bool
    let presentingDirectory: Bool
  }

  private var interactionSignature: InteractionSignature {
    InteractionSignature(
      tab: selectedSidebarTab,
      depth: homePath.count,
      presentingCover: isPresentingCover,
      presentingDirectory: showingFollowingDirectory)
  }

  /// Keeps a long-idle Home from going stale in place. Once nothing has been
  /// touched for `idleAutoRefreshDelay`, refreshes unforced — so
  /// `autoRefreshStaleInterval` decides whether a network call is actually
  /// needed and caps how often one happens while the idle continues. Silent by
  /// design: no toast and no focus restore, so the only visible effect is cards
  /// quietly becoming current.
  ///
  /// The one-minute tick costs a handful of comparisons and does not keep the
  /// Apple TV awake (only `isIdleTimerDisabled` and active playback do that);
  /// tvOS suspends the app — and this loop with it — when it sleeps, and the
  /// `scenePhase` handler covers the resume.
  private func runIdleAutoRefreshLoop() async {
    while !Task.isCancelled {
      try? await Task.sleep(for: idleAutoRefreshTick)
      guard !Task.isCancelled else { return }
      guard canIdleAutoRefresh else { continue }
      await refreshHomeSections(force: false)
    }
  }

  private var canIdleAutoRefresh: Bool {
    guard homeRefresh.hasCompletedInitialLoad else { return false }
    guard isForeground else { return false }
    guard selectedSidebarTab == .home, homePath.isEmpty else { return false }
    guard !isPresentingCover, !showingFollowingDirectory else { return false }
    // A manual refresh is already running.
    guard refreshToast == nil else { return false }
    return Date().timeIntervalSince(interactionClock.lastInteractionAt) >= idleAutoRefreshDelay
  }

  /// Manual/account refreshes still queue; restoration events belong to startup.
  private func refreshHomeSections(force: Bool) async {
    await homeRefresh.refresh {
      await runHomeRefreshChain(force: force)
    }
  }

  /// On first load, start personalization as soon as both live rosters are ready,
  /// without waiting for the offline follow-category profile when we have seeds.
  private func runHomeRefreshChain(force: Bool) async {
    let updateFollows = force || shouldAutoRefreshFollowedChannels()
    let updateRecommendations = force || shouldAutoRefreshRecommendations()
    let waitingForFirstRoster = followingInitiallyLoading
    if waitingForFirstRoster { personalizedWaitingForRoster = true }
    async let recommendationsDone: Void = updateRecommendations ? recommendations.refresh() : ()
    if updateFollows { await follows.refresh(using: auth) }
    if !waitingForFirstRoster || personalizedWaitingForRoster {
      personalizedWaitingForRoster = false
      await refreshPersonalizedIfNeeded(force: force)
    }
    await recommendationsDone
    guard !Task.isCancelled, updateFollows || updateRecommendations else { return }
    publishTopShelfSnapshot()
    kickRefreshRevision &+= 1
  }

  private func refreshPersonalizedIfNeeded(force: Bool) async {
    guard !followingInitiallyLoading else {
      personalizedWaitingForRoster = true
      return
    }
    guard force || shouldAutoRefreshPersonalized() else { return }
    async let updatedAffinity: Void = affinity.refreshIfNeeded()
    await personalized.refresh(
      follows: kick.mergedFollowing(follows.isUsingDemoData ? [] : follows.channels),
      followedCategories: follows.isUsingDemoData || !StreamPlatformPreferences.shared.selection.includesTwitch
        ? [:] : follows.followedCategories,
      followedLogins: (StreamPlatformPreferences.shared.selection.includesTwitch ? follows.followedLogins : [])
        .union(kick.isConnected ? kick.directory.map { $0.followedChannel.channelKey } : []),
      history: watchHistory,
      discovery: recommendations,
      feedback: feedback.snapshot,
      affinity: affinity.snapshot
    )
    await updatedAffinity
  }

  /// Banishes a recommended channel: records the "Not interested" feedback,
  /// drops it from the rails immediately, and learns its title as a soft negative
  /// signal so look-alikes stop resurfacing.
  private func markNotInterested(_ channel: FollowedChannel) {
    feedback.markNotInterested(channel)
    personalized.remove(login: channel.channelKey)
    recomputeTopStreams()
  }

  private func publishTopShelfSnapshot() {
    TopShelfPublisher.publish(
      followed: kick.mergedFollowing(follows.isUsingDemoData && kick.isConnected ? [] : follows.channels),
      isUsingDemoData: follows.isUsingDemoData && !kick.isConnected,
      recommended: KickUnifiedFeed.sortedByViewers(
        kick.mergedRecommendations(recommendations.channels, blocked: feedback.blockedLogins))
    )
  }

  /// Presents the player for a channel requested via deep link (Top Shelf).
  /// Prefers a fully-populated channel from loaded data, otherwise builds a
  /// minimal placeholder — the player only needs the login to start playback.
  private func openDeepLinkedChannelIfNeeded(_ key: String?) {
    guard let key, !key.isEmpty
    else { return }
    let platform: LivePlatform = key.hasPrefix("kick:") ? .kick : .twitch
    guard StreamPlatformPreferences.shared.selection.includes(platform) else {
      deepLinkRouter.pendingChannelLogin = nil
      multiview.notice = PlatformLiveTarget.Failure.disabledPlatform(platform).localizedDescription
      return
    }
    let login = platform == .kick ? String(key.dropFirst(5)) : key

    let match = (follows.channels + recommendations.channels + kick.directory.map(\.followedChannel)).first {
      $0.channelKey == key
    }

    var channel = match ?? FollowedChannel(
      id: key,
      login: login,
      displayName: login,
      title: "",
      gameName: "",
      viewerCount: nil,
      thumbnailURL: nil,
      profileImageURL: nil,
      isLive: true
    )
    channel.platform = platform
    selectedChannel = channel

    deepLinkRouter.pendingChannelLogin = nil
  }

  /// After the channel page is dismissed via a "Watch Live" button (this channel
  /// or a "More like this" pick), start playback for that channel. Runs from the
  /// cover's `onDismiss` so the player cover presents cleanly after the
  /// channel-page cover has fully gone away.
  private func presentPendingWatchIfNeeded() {
    guard let channel = pendingWatchChannel else { return }
    pendingWatchChannel = nil
    selectedChannel = channel
  }

  /// Acts on the current "just went live" toast: dismisses it and starts
  /// playback for the channel. Reuses a loaded `FollowedChannel` when we already
  /// have one, otherwise a minimal placeholder (the player only needs the login).
  private func watchGoLive() {
    guard let event = goLive.pending else { return }
    goLive.watch()

    let match = (follows.channels + recommendations.channels).first {
      $0.channelKey == event.login.lowercased()
    }
    selectedChannel = match ?? FollowedChannel(
      id: event.login,
      login: event.login,
      displayName: event.displayName,
      title: "",
      gameName: event.gameName,
      viewerCount: nil,
      thumbnailURL: nil,
      profileImageURL: nil,
      isLive: true
    )
  }

  private func shouldAutoRefreshFollowedChannels() -> Bool {
    follows.needsRefresh(staleAfter: autoRefreshStaleInterval)
  }

  private func shouldAutoRefreshRecommendations() -> Bool {
    guard !recommendations.isLoading else { return false }
    guard let lastUpdatedAt = recommendations.lastUpdatedAt else { return true }
    return Date().timeIntervalSince(lastUpdatedAt) >= autoRefreshStaleInterval
  }

  private func shouldAutoRefreshPersonalized() -> Bool {
    guard !personalized.isLoading else { return false }
    guard let lastUpdatedAt = personalized.lastUpdatedAt else { return true }
    return Date().timeIntervalSince(lastUpdatedAt) >= autoRefreshStaleInterval
  }
}

#Preview {
  HomeView(deepLinkRouter: DeepLinkRouter())
    .environment(AppEnvironment())
}

// MARK: - Home presentation helpers

/// Cache only the smooth gradients, not the foreground. A full 4K texture costs
/// 32 MB, and drawing the gradients on every scroll frame stalls older Apple TVs.
private struct TabBackground: View {
  let palette: ThemePalette

  var body: some View {
    GeometryReader { proxy in
      let scale: CGFloat = 4
      AppBackground(palette: palette)
        .frame(width: proxy.size.width, height: proxy.size.height)
        .scaleEffect(1 / scale)
        .frame(width: proxy.size.width / scale, height: proxy.size.height / scale)
        .drawingGroup(opaque: true)
        .scaleEffect(scale, anchor: .topLeading)
    }
    .ignoresSafeArea()
  }
}

/// Records when Home was last touched, for the idle auto-refresh. A reference
/// type so `HomeView` can stamp it on every focus move without triggering a
/// SwiftUI invalidation — nothing in `body` reads it.
@MainActor
final class InteractionClock {
  var lastInteractionAt = Date()
}

/// Serializes Home's rail refreshes. A reference type for the same reason as
/// `InteractionClock`: `body` never reads it, so it must not invalidate.
@MainActor
final class HomeRefreshCoordinator {
  private var inFlight: Task<Void, Never>?
  private var startup: Task<Void, Never>?
  private(set) var hasCompletedInitialLoad = false

  func start(
    account: @escaping @MainActor () -> HomeAccountIdentity,
    restore: @escaping @MainActor () async -> Void,
    load: @escaping @MainActor () async -> Void
  ) async {
    guard !hasCompletedInitialLoad else { return }
    if let startup {
      await startup.value
      return
    }
    let task = Task {
      await restore()
      guard !Task.isCancelled else { return }
      // Restoration changes are already included. A real account switch during
      // the first fetch needs a new pass, not a result from the previous account.
      var loadedAccount: HomeAccountIdentity
      repeat {
        loadedAccount = account()
        await load()
        guard !Task.isCancelled else { return }
      } while loadedAccount != account()
      hasCompletedInitialLoad = true
    }
    startup = task
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    if startup == task { startup = nil }
  }

  func refresh(_ load: @escaping @MainActor () async -> Void) async {
    let previous = inFlight
    let chain = Task {
      await previous?.value
      guard !Task.isCancelled else { return }
      await load()
    }
    inFlight = chain
    await withTaskCancellationHandler {
      await chain.value
    } onCancel: {
      chain.cancel()
    }
    if inFlight == chain { inFlight = nil }
  }

  func accountChanged(_ load: @escaping @MainActor () async -> Void) async {
    guard hasCompletedInitialLoad else { return }
    await refresh(load)
  }
}

struct HomeAccountIdentity: Equatable {
  let userID: String?
  let authenticated: Bool

  @MainActor init(_ auth: TwitchAuthSession) {
    userID = auth.userID
    authenticated = auth.isAuthenticated
  }
}

/// A YouTube-only live stream the viewer chose to play (no Twitch equivalent),
/// identified by its live video ID.
struct YouTubePlaybackTarget: Identifiable {
  let id = UUID()
  let videoID: String
  let title: String?
}
