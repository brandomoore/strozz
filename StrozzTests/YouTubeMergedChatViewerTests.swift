import Observation
import XCTest

#if os(tvOS)
@testable import Strozz
#else
@testable import StrozzMobile
#endif

@MainActor
final class YouTubeMergedChatViewerTests: XCTestCase {
  func testBundledVerificationDropsExpiredAndConflictingOwners() throws {
    let seed = Data(#"""
      {"one":{"id":"UCabcdefghijklmnopqrstuv","at":3000000000},
       "two":{"id":"UCabcdefghijklmnopqrstuv","at":3000000000},
       "old":{"id":"UCabcdefghijklmnopqrstuw","at":1},
       "fresh":{"id":"UCabcdefghijklmnopqrstux","at":3000000000}}
      """#.utf8)
    XCTAssertEqual(try TwitchYouTubeAliasService.verifiedAliases(seed, now: Date(timeIntervalSince1970: 3000010)),
                   ["fresh": "UCabcdefghijklmnopqrstux"])
  }

  func testHomeChecksUnlistedCardsWithoutPlaybackAndShowsLiveBadgeWithoutCount() async throws {
    let service = YouTubeConcurrentViewersService(kick: KickDiscoveryService(follows: KickFollowingStore())) { _ in
      .init(viewers: nil)
    }
    let twitch = FollowedChannel(id: "a", login: "unlisted_fixture", displayName: "A", title: "",
      gameName: "", viewerCount: 33, thumbnailURL: nil, profileImageURL: nil, isLive: true)
    let kick = KickChannel(slug: "fixture-b", displayName: "B", title: "", category: "", viewerCount: 12,
      isLive: true, chatroomID: nil, imageURL: nil).followedChannel
    for card in [twitch, kick] {
      let target = try XCTUnwrap(service.target(for: card))
      XCTAssertEqual(target, .profile(card.platform, card.login))
      let updated = expectation(description: card.login)
      withObservationTracking { _ = service.hasYouTubeSimulcast(card) } onChange: { updated.fulfill() }
      let task = Task { await service.observe(target) }
      defer { task.cancel() }
      await fulfillment(of: [updated], timeout: 2)
      XCTAssertTrue(service.hasYouTubeSimulcast(card))
      XCTAssertEqual(service.total(for: card), card.viewerCount)
    }
  }

  func testPartialAliasDownloadKeepsBundledCreatorLinksAndAcceptsCorrections() throws {
    let download = Data(#"{"map":{"Fuslie":"UCNewID","unverified":"@notAnID"}}"#.utf8)
    let updated = try XCTUnwrap(TwitchYouTubeAliasService.aliases(includingDownload: download))
    let id = try XCTUnwrap(updated["ludwig"])
    XCTAssertEqual(ChatService.makeYouTubeLiveLookupURL(from: id),
      URL(string: "https://www.youtube.com/channel/UCrPseYLGpNygVi34QpGNqpA/live"))
    XCTAssertEqual(updated["fuslie"], "UCNewID")
    XCTAssertEqual(updated["jynxzi"], "UCjiXtODGCCulmhwypZAWSag")
    XCTAssertEqual(updated["theburntpeanut"], "UCMNEVbszv8ZyvSXoTn3yhpQ")
    XCTAssertEqual(CreatorSourceResolver.uniqueKey(for: id, in: updated, youtube: true), "ludwig")
    // His Twitch profile points to the uploads channel, not the simulcast.
    XCTAssertEqual(CreatorSourceResolver.uniqueKey(for: "UCLldJScHWCtsFlfanYXS8nQ", in: updated, youtube: true),
      "stableronaldo")
    XCTAssertEqual(CreatorSourceResolver.uniqueKey(for: "UCs3l6DsCu9ZOXkJkvskEsrQ", in: updated, youtube: true),
      "nadeshot")
    XCTAssertNil(updated["unverified"])
  }

  func testLinkedChannelRequiresItsOwnLivePlayerEvenAfterWatchRedirect() throws {
    let channel = "UCbJ-1yM55NHrR1GS9hhPuvg"
    let redirect = URL(string: "https://www.youtube.com/watch?v=abcdefghijk")
    let html = #"""
      var ytInitialPlayerResponse = {"videoDetails":{"videoId":"abcdefghijk","channelId":"\#(channel)","isLive":true}};
      {"originalViewCount":"196"}
      """#
    XCTAssertEqual(try AltSourceService.liveVideoID(in: html, finalURL: redirect, expectedChannel: channel), "abcdefghijk")
    XCTAssertEqual(YouTubeConcurrentViewersService.liveViewerCount(in: html), 196)
    XCTAssertThrowsError(try AltSourceService.liveVideoID(
      in: html, finalURL: redirect, expectedChannel: "UC" + channel.dropFirst(2).lowercased()))
    let other = URL(string: "https://www.youtube.com/watch?v=otherlive12")
    XCTAssertThrowsError(try AltSourceService.liveVideoID(in: html, finalURL: other, expectedChannel: channel))
    for invalid in [
      html.replacingOccurrences(of: "channelId", with: "missing"),
      html.replacingOccurrences(of: "true", with: "false"),
      #"{"videoId":"abcdefghijk","isLiveNow":true}"#,
    ] {
      XCTAssertThrowsError(try AltSourceService.liveVideoID(in: invalid, finalURL: redirect, expectedChannel: channel))
    }
  }

  func testDirectoryCandidateRequiresOwnedLivePlayerAndUnambiguousTwitchBacklink() async throws {
    let id = "UCabcdefghijklmnopqrstuv"
    let data = Data(#"{"youtube":[{"login":"newcreator","ids":["\#(id)"]}]}"#.utf8)
    let directory = try await YouTubeConcurrentViewersService.directory(data)
    let candidate = try XCTUnwrap(directory["newcreator"]?.first)
    func video(_ description: String, owner: String = id) throws -> String {
      let html = #"""
        var ytInitialPlayerResponse = {"videoDetails":{"videoId":"abcdefghijk","channelId":"\#(owner)","isLive":true,"shortDescription":"\#(description)"}};
        """#
      return try AltSourceService.liveVideoID(in: html, finalURL: nil, expectedChannel: candidate, requiringTwitch: "newcreator")
    }
    XCTAssertEqual(try video("Watch https://www.twitch.tv/NewCreator/"), "abcdefghijk")
    XCTAssertEqual(try video("Subscribe: https://subs.twitch.tv/NewCreator"), "abcdefghijk")
    XCTAssertThrowsError(try video("twitch.tv/newcreator", owner: "UCdifferent"))
    XCTAssertThrowsError(try video("https://not-twitch.tv/newcreator"))
    XCTAssertThrowsError(try video("twitch.tv/newcreator twitch.tv/guest"))
    XCTAssertThrowsError(try video("twitch.tv/newcreator2"))
  }

  private var bootstrapHTML: String {
    #"""
      {"continuation":"unrelated","INNERTUBE_API_KEY":"test\u0026key",
      "INNERTUBE_CLIENT_VERSION":"v\u003d1","isLiveNow":true,"originalViewCount":"14841",
      "liveChatRenderer":{"continuation":"one\/two\\three\u003d"}}
      """#
  }

  func testBootstrapKeepsLiveChatPrecedenceAndDecodesJSONEscapesOnce() async throws {
    let parsed = try await ChatService.parseYouTubeBootstrap(Data(bootstrapHTML.utf8))
    XCTAssertEqual(parsed.apiKey, "test&key")
    XCTAssertEqual(parsed.clientVersion, "v=1")
    XCTAssertEqual(parsed.continuation, "one/two\\three=")
    XCTAssertEqual(parsed.concurrentViewers, 14_841)
  }

  func testLookupResolvesEscapedCanonicalURLAndFinalRedirectWithoutScanningInvalidHTML() async throws {
    let html = #"{"canonicalUrl":"https:\/\/www.youtube.com\/watch?v\u003dAbcd_12-xyz"}"#
    let canonical = try await ChatService.resolveYouTubeLookup(Data(html.utf8), finalURL: nil)
    XCTAssertEqual(canonical, "Abcd_12-xyz")
    let redirected = try await ChatService.resolveYouTubeLookup(Data("not HTML".utf8),
      finalURL: URL(string: "https://www.youtube.com/watch?v=Abcd_12-xyz"))
    XCTAssertEqual(redirected, "Abcd_12-xyz")
    let missing = try await ChatService.resolveYouTubeLookup(Data(#"{"videoId":"invalid"}"#.utf8), finalURL: nil)
    XCTAssertNil(missing)
  }

  func testBootstrapFallbackAndMalformedEscapesRemainExplicitFailures() async throws {
    let fallback = #"{"INNERTUBE_API_KEY":"test","INNERTUBE_CLIENT_VERSION":"v1","continuation":"fallback"}"#
    let parsed = try await ChatService.parseYouTubeBootstrap(Data(fallback.utf8))
    XCTAssertEqual(parsed.continuation, "fallback")
    for invalid in [
      #"{"INNERTUBE_API_KEY":"bad\u00zz","INNERTUBE_CLIENT_VERSION":"v1","continuation":"c"}"#,
      #"{"INNERTUBE_API_KEY":"test","INNERTUBE_CLIENT_VERSION":"v1"}"#,
    ] {
      do {
        _ = try await ChatService.parseYouTubeBootstrap(Data(invalid.utf8))
        XCTFail("Invalid bootstrap must not become a successful chat connection")
      } catch {
        XCTAssertEqual(error.localizedDescription, "Could not initialize YouTube live chat.")
      }
    }
  }

  func testCancelledBootstrapDoesNotReturnAStaleChatConnection() async {
    let data = Data(bootstrapHTML.utf8)
    let parsing = Task { try await ChatService.parseYouTubeBootstrap(data) }
    parsing.cancel()
    do {
      _ = try await parsing.value
      XCTFail("Cancelled chat work must not publish its bootstrap")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
  }

  func testOptInLargeUnicodeBootstrapKeepsMainActorResponsive() async throws {
    guard ProcessInfo.processInfo.environment["STROZZ_YOUTUBE_PARSER_PERFORMANCE"] == "1" else {
      throw XCTSkip("Opt in on an isolated simulator to measure large watch-page parsing.")
    }
    let page = Data((String(repeating: "視聴者 café 👋 chat ", count: 100_000) + bootstrapHTML).utf8)
    var maximumMainDelay = 0.0
    let heartbeat = Task { @MainActor in
      var previous = ContinuousClock.now
      for _ in 0..<50 {
        try await Task.sleep(for: .milliseconds(5))
        let now = ContinuousClock.now
        let interval = previous.duration(to: now).components
        maximumMainDelay = max(maximumMainDelay, Double(interval.seconds) + Double(interval.attoseconds) / 1e18)
        previous = now
      }
    }
    let started = ContinuousClock.now
    for _ in 0..<4 {
      let parsed = try await ChatService.parseYouTubeBootstrap(page)
      XCTAssertEqual(parsed.continuation, "one/two\\three=")
    }
    try await heartbeat.value
    let elapsed = started.duration(to: .now).components
    print("YOUTUBE_PARSE bytes=\(page.count) iterations=4 elapsed_seconds=\(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) max_main_interval_seconds=\(maximumMainDelay)")
    XCTAssertLessThan(maximumMainDelay, 0.1, "Watch-page parsing must not hold playback's main actor")
  }

  func testLiveWatchPageSuppliesMergedChatViewerCountWithoutAlias() {
    let html = """
      {"isLiveNow":true,"originalViewCount":"14841"}
      """
    XCTAssertEqual(
      YouTubeConcurrentViewersService.concurrentViewers(inWatchHTML: html), 14_841)
  }

  func testRecordedVideoTotalIsNotShownAsLiveViewers() {
    let html = """
      {"isLiveNow":false,"originalViewCount":"14841"}
      """
    XCTAssertNil(YouTubeConcurrentViewersService.concurrentViewers(inWatchHTML: html))
  }

  func testVisibleCardsShareOneLateLookupWithoutChangingFeedCounts() async throws {
    let started = expectation(description: "YouTube lookup started")
    let (result, continuation) = AsyncStream<Int>.makeStream()
    let service = YouTubeConcurrentViewersService(kick: KickDiscoveryService(follows: KickFollowingStore())) { target in
      XCTAssertEqual(target, .channel("@linked"))
      started.fulfill()
      for await count in result { return .init(viewers: count) }
      return nil
    }
    var linked = KickChannel(slug: "stream", displayName: "Stream", title: "", category: "", viewerCount: 7,
      isLive: true, chatroomID: nil, imageURL: nil)
    linked.youtubeTarget = "@linked"
    let card = linked.followedChannel
    let other = FollowedChannel(id: "other", login: "other", displayName: "Other", title: "",
      gameName: "", viewerCount: 15, thumbnailURL: nil, profileImageURL: nil, isLive: true)
    func ranked() -> [String] {
      KickUnifiedFeed.sortedByViewers([card, other], total: service.total(for:)).map(\.channelKey)
    }
    XCTAssertEqual(ranked(), ["other", "kick:stream"])
    let target = try XCTUnwrap(service.target(for: card))
    let first = Task { await service.observe(target) }
    let second = Task { await service.observe(target) }
    defer { first.cancel(); second.cancel(); continuation.finish() }
    await fulfillment(of: [started], timeout: 2)
    XCTAssertEqual(service.total(for: card), 7)
    XCTAssertFalse(service.hasYouTubeSimulcast(card))
    let updated = expectation(description: "YouTube badge update")
    withObservationTracking { _ = ranked() } onChange: { updated.fulfill() }
    continuation.yield(20)
    await fulfillment(of: [updated], timeout: 2)
    XCTAssertEqual(service.total(for: card), 27)
    XCTAssertEqual(ranked(), ["kick:stream", "other"])
    XCTAssertTrue(service.hasYouTubeSimulcast(card))
    XCTAssertEqual(card.combinedViewerCount, 7)
    linked.youtubeTarget = nil
    XCTAssertEqual(service.total(for: linked.followedChannel), 7)
  }

  func testYouTubeChatDisconnectClearsItsViewerCount() {
    let chat = ChatService()
    chat.youtubeConcurrentViewers = 14_841
    chat.stopYouTubeLoop(clearStatus: true)
    XCTAssertNil(chat.youtubeConcurrentViewers)
  }

  #if os(tvOS)
  func testPlayerUsesMergedChatCountWithoutSnapshotAlias() {
    let player = PlayerView(channel: "valkyrae", auth: TwitchAuthSession())
    player.chat.youtubeConcurrentViewers = 14_841
    XCTAssertEqual(player.youtubeViewerCountForCurrentStream, 14_841)
  }
  #endif
}
