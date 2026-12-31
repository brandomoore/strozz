import XCTest

@MainActor
final class HomeDevicePerformanceTests: XCTestCase {
  private let app = XCUIApplication()

  private func launchHome(arguments: [String] = []) -> XCUIElement {
    continueAfterFailure = false
    XCUIRemote.shared.press(.home)
    Thread.sleep(forTimeInterval: 2)
    app.launchEnvironment["STROZZ_MUTE_PLAYBACK"] = "1"
    app.launchArguments = ["-didChooseStreamPlatforms", "YES", "-hasPromptedFirstLaunchSignIn", "YES"] + arguments
    let start = ProcessInfo.processInfo.systemUptime
    app.launch()
    let focused = app.buttons.matching(NSPredicate(
      format: "hasFocus == true AND identifier BEGINSWITH 'following-' AND NOT (identifier IN %@)",
      ["following-refresh", "following-directory", "following-status", "following-retry", "following-retry-cached"]
    )).firstMatch
    XCTAssertTrue(focused.waitForExistence(timeout: 30))
    print("HOME first focus ms", (ProcessInfo.processInfo.systemUptime - start) * 1000, focused.identifier)
    print("HOME rail", app.staticTexts["following-title"].label)
    return focused
  }

  func testHomeScroll() throws {
    guard #available(tvOS 26, *), ProcessInfo.processInfo.environment["STROZZ_HOME_PERF"] == "1" else {
      throw XCTSkip("Opt in on an idle Apple TV with at least seven live Following or Trending cards.")
    }
    defer { app.terminate() }
    let focused = launchHome()
    let initial = focused.identifier
    let options = XCTMeasureOptions()
    options.iterationCount = 2
    measure(metrics: [XCTHitchMetric(application: app), XCTCPUMetric(application: app),
                      XCTMemoryMetric(application: app)], options: options) {
      for _ in 0..<6 { XCUIRemote.shared.press(.right) }
      let last = focused.identifier
      XCTAssertNotEqual(initial, last)
      for _ in 0..<6 { XCUIRemote.shared.press(.left) }
      XCTAssertEqual(focused.identifier, initial)
    }
    capture("Home after scrolling")
    XCUIRemote.shared.press(.down)
    let lower = app.buttons.matching(NSPredicate(
      format: "hasFocus == true AND (identifier BEGINSWITH 'foryou-' OR identifier BEGINSWITH 'topstreams-')"
    )).firstMatch
    XCTAssertTrue(lower.waitForExistence(timeout: 5))
    let hasPersonalized = lower.identifier.hasPrefix("foryou-")
    if hasPersonalized {
      XCUIRemote.shared.press(.down)
      XCTAssertTrue(lower.identifier.hasPrefix("topstreams-"))
    }
    XCUIRemote.shared.press(.down)
    let category = app.buttons.matching(NSPredicate(
      format: "hasFocus == true AND identifier BEGINSWITH 'category-'"
    )).firstMatch
    XCTAssertTrue(category.waitForExistence(timeout: 5))
    let firstCategory = category.identifier
    XCUIRemote.shared.press(.right)
    XCTAssertNotEqual(category.identifier, firstCategory)
    capture("Focused category")
    XCUIRemote.shared.press(.up)
    XCTAssertTrue(lower.waitForExistence(timeout: 5))
    if hasPersonalized { XCUIRemote.shared.press(.up) }
    XCUIRemote.shared.press(.up)
    XCTAssertTrue(focused.waitForExistence(timeout: 5))
  }

  func testHomePosterFocus() throws {
    guard ProcessInfo.processInfo.environment["STROZZ_HOME_PERF"] == "1" else {
      throw XCTSkip("Opt in on an idle test Apple TV.")
    }
    defer { app.terminate() }
    let focused = launchHome(arguments: ["-appTheme", "light", "-disableLiquidGlass", "YES",
                                         "-cardPresentation", "poster"])
    var seen = [focused.identifier]
    for _ in 0..<6 {
      XCUIRemote.shared.press(.right)
      seen.append(focused.identifier)
    }
    XCTAssertEqual(Set(seen).count, seen.count, "Each press should reach a new live card")
    capture("Light opaque poster")
    Thread.sleep(forTimeInterval: 8)
    capture("Light opaque poster after preview delay")
    XCUIRemote.shared.press(.left)
    XCTAssertEqual(focused.identifier, seen[seen.count - 2])
  }

  private func capture(_ name: String) {
    let frame = XCTAttachment(screenshot: app.screenshot())
    frame.name = name
    frame.lifetime = .keepAlways
    add(frame)
  }

  #if DEBUG
  func testBackRestoresSelectedFollowingCard() throws {
    guard ProcessInfo.processInfo.environment["STROZZ_HOME_PLAYBACK_PERF"] == "1" else {
      throw XCTSkip("Opt in to muted live playback on an idle test Apple TV.")
    }
    defer { app.terminate() }
    #if targetEnvironment(simulator)
    // Use the live Trending roster in the same rail without requiring iCloud.
    let focused = launchHome(arguments: ["-icloudAccountSignedOut", "YES"])
    #else
    let focused = launchHome()
    #endif
    let first = focused.identifier
    XCUIRemote.shared.press(.right)
    let selected = focused.identifier
    XCTAssertNotEqual(selected, first)
    let card = app.buttons[selected]
    XCUIRemote.shared.press(.select)
    let ready = app.descendants(matching: .any).matching(NSPredicate(
      format: "identifier == 'player-video-surface' AND value == 'Ready'")).firstMatch
    XCTAssertTrue(ready.waitForExistence(timeout: 30))
    XCUIRemote.shared.press(.menu)
    let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: card)
    XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 2), .completed)
    Thread.sleep(forTimeInterval: 3)
    XCTAssertTrue(card.hasFocus)
    XCUIRemote.shared.press(.left)
    XCTAssertFalse(card.hasFocus)
  }

  func testHomeLivePlayback() throws {
    guard ProcessInfo.processInfo.environment["STROZZ_HOME_PLAYBACK_PERF"] == "1" else {
      throw XCTSkip("Opt in to muted live playback on an idle test Apple TV.")
    }
    defer { app.terminate() }
    let focused = launchHome()
    try XCTSkipIf(focused.identifier.hasPrefix("following-youtube:")
      || focused.identifier.hasPrefix("following-yt-"), "Requires a native stream.")
    let start = ProcessInfo.processInfo.systemUptime
    XCUIRemote.shared.press(.select)
    let video = app.descendants(matching: .any)["player-video-surface"].firstMatch
    XCTAssertTrue(video.waitForExistence(timeout: 20))
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Ready'"), object: video)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
    print("HOME select to ready ms", (ProcessInfo.processInfo.systemUptime - start) * 1000)
    Thread.sleep(forTimeInterval: 90)
    XCTAssertEqual(video.value as? String, "Ready")
    XCUIRemote.shared.press(.menu)
    XCTAssertTrue(focused.waitForExistence(timeout: 10))
  }
  #endif
}
