import XCTest

#if os(tvOS)
@testable import Strozz
#else
@testable import StrozzMobile
#endif

@MainActor
final class PersonalizedRecommendationsTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private typealias Engine = PersonalizedRecommendationsService

  private func day(_ age: Int, _ game: String, _ title: String = "") -> WatchDay {
    WatchDay(date: now.addingTimeInterval(-Double(age) * 86400), category: game,
      topics: Array(WatchDay.topics(in: title)))
  }

  private func entry(_ login: String, _ days: [WatchDay]?, count: Int = 1) -> WatchHistoryEntry {
    WatchHistoryEntry(login: login, displayName: login, gameName: "Chess",
      lastWatchedAt: now, watchCount: count, days: days)
  }

  func testPlaybackNeedsTwoActiveMinutesWithoutCountingPausesOrSuspension() {
    var watch = RecommendationWatch()
    for tick in 0...90 { XCTAssertFalse(watch.qualifies("a", playing: true, uptime: Double(tick))) }
    XCTAssertFalse(watch.qualifies("a", playing: false, uptime: 91))
    XCTAssertFalse(watch.qualifies("a", playing: true, uptime: 150))
    for tick in 500..<530 { XCTAssertFalse(watch.qualifies("a", playing: true, uptime: Double(tick))) }
    XCTAssertTrue(watch.qualifies("a", playing: true, uptime: 530))
    XCTAssertFalse(watch.qualifies("a", playing: true, uptime: 531))
    XCTAssertFalse(watch.qualifies("b", playing: true, uptime: 532))
  }

  func testEventHoppingAndLastGameOfVarietyCreatorDoNotCreateAnInterest() {
    let entries = [
      entry("variety", [day(0, "Chess"), day(2, "OoT", "Speedruns"), day(5, "OoT", "Speedrun")], count: 80),
      entry("event", [day(0, "Chess")]),
      entry("old", [day(20, "WoW"), day(21, "WoW")]),
    ]
    let profile = Engine.buildProfile(follows: [], followedCategories: ["GTA V": 3, "WoW": 1],
      entries: entries, now: now)
    XCTAssertEqual(Set(profile.rankedCategories), ["OoT", "GTA V"])
    XCTAssertEqual(profile.topics, ["speedrun"])
    XCTAssertGreaterThan(SimilarChannelsEngine.topicMatch(title: "", tags: ["Speedrunning"], topics: profile.topics),
      SimilarChannelsEngine.topicMatch(title: "Casual", tags: [], topics: profile.topics))
    XCTAssertTrue(Engine.buildProfile(follows: [], followedCategories: [:], entries: [entries[2]], now: now)
      .categoryWeights.isEmpty)
  }

  func testLegacyCountsOnlySupportRepeatCreatorsNotTheirLatestCategory() {
    let regular = entry("regular", nil, count: 30)
    let event = entry("event", nil, count: 2)
    XCTAssertGreaterThan(regular.creatorWeight(now: now), 0)
    XCTAssertEqual(event.creatorWeight(now: now), 0)
    XCTAssertTrue(Engine.buildProfile(follows: [], followedCategories: [:],
      entries: [regular, event], now: now).categoryWeights.isEmpty)
  }

  func testCommunityMatchCanCrossGamesWithoutASimilarityGraph() {
    let regular = entry("regular", [day(0, "GTA V", "City RP"), day(3, "GTA V", "City roleplay")])
    let profile = Engine.buildProfile(follows: [], followedCategories: [:], entries: [regular], now: now)
    func channel(_ login: String, title: String) -> FollowedChannel {
      FollowedChannel(id: login, login: login, displayName: login, title: title, gameName: "Other",
        viewerCount: 100, thumbnailURL: nil, profileImageURL: nil, isLive: true)
    }
    let candidates = [channel("unrelated", title: "Exploring the city"), channel("new", title: "City RP"),
      channel("blocked", title: "City roleplay")]
    let picks = Engine.communityPicks(candidates, profile: profile,
      feedback: RecommendationFeedback(blockedLogins: ["blocked"], mutedTitleTokens: [:]))
    XCTAssertEqual(picks.map(\.login), ["new"])
  }

  func testMultipleCreatorLinksOutrankSingleLinksAndRespectExclusions() {
    let map = StreamerAffinityMap(neighbors: [
      "a": ["solo", "shared", "blocked"], "b": ["shared", "followed"], "blocked": ["unrelated"]
    ])
    let results = Engine.affinityCandidates(regulars: [], follows: ["a", "b", "blocked"],
      affinity: map, exclude: ["a", "b", "blocked", "followed"], blocked: ["blocked"])
    XCTAssertEqual(results, ["shared", "solo"])
  }
}
