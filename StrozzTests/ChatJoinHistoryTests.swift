import XCTest
#if os(tvOS)
@testable import Strozz
#else
@testable import StrozzMobile
#endif

@MainActor
final class ChatJoinHistoryTests: XCTestCase {
  private let join = Date(timeIntervalSince1970: 1_700_000_000)

  private func response(_ body: Data) -> NetworkClient.DataLoader {
    { request in
      (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
  }

  func testTwitchBackfillPrecedesLiveAndDeduplicatesBothArrivalOrders() async throws {
    let chat = ChatService()
    defer { chat.disconnect() }
    let lines = (0..<22).map {
      "@id=\($0);tmi-sent-ts=\(1_699_999_900_000 + $0) :viewer!v@h PRIVMSG #room :line-\($0)"
    }
    let data = try JSONEncoder().encode(["messages": lines])
    await chat.handle(lines[21])
    await chat.loadJoinHistory(.twitch("room"), before: join, load: response(data)).value
    await chat.handle(lines[20])
    XCTAssertEqual(chat.messages.map(\.text), (2..<22).map { "line-\($0)" })
    XCTAssertTrue(chat.pendingAppends.isEmpty)
    XCTAssertTrue(chat.messages.allSatisfy { $0.segments != nil })
  }

  func testKickUsesChannelNotSocketIDAndRetainsNewestTwentyInOrder() async throws {
    let profile = Data(#"{"id":42,"slug":"room","chatroom":{"id":7},"livestream":null}"#.utf8)
    let channel = try KickPlaybackService.parseChannel(profile, requestedSlug: "room").channel
    let id = try XCTUnwrap(channel.channelID)
    let request = try ChatService.HistoryRoom.kick(id).request(before: join)
    XCTAssertEqual(request.url?.path, "/api/v2/channels/42/messages")
    let rows = (0..<25).reversed().map { i -> [String: Any] in
      ["id": "\(i)", "chat_id": 42, "sender": ["username": "viewer"],
       "content": "line-\(i) [emote:12:Wave]", "created_at": join.addingTimeInterval(Double(i - 30)).ISO8601Format()]
    }
    let data = try JSONSerialization.data(withJSONObject: ["data": ["messages": rows]])
    let chat = ChatService()
    defer { chat.disconnect() }
    await chat.loadJoinHistory(.kick(id), before: join, load: response(data)).value
    XCTAssertEqual(chat.messages.map(\.text), (5..<25).map { "line-\($0) Wave" })
    XCTAssertNotNil(chat.messages.first?.kickEmoteURLs["Wave"])
    let repeated = try await ChatService.kickHistory(data, channelID: id, before: join)
    XCTAssertTrue(chat.filterAndRememberKickMessages(repeated).isEmpty)
  }

  func testMergedHistoryDoesNotCountAsLiveTrafficInEitherOrder() async throws {
    let lines = (0..<20).map { "@id=\($0);tmi-sent-ts=1699999900000 :v!v@h PRIVMSG #room :msg-\($0)" }
    let twitch = response(try JSONEncoder().encode(["messages": lines]))
    let rows = (0..<20).map { i in
      ["id": "\(i)", "chat_id": 42, "sender": ["username": "viewer"],
       "content": "kick-\(i)", "created_at": "2023-11-14T22:13:19.123Z"] as [String: Any]
    }
    let kick = response(try JSONSerialization.data(withJSONObject: ["data": ["messages": rows]]))
    for twitchFirst in [false, true] {
      let chat = ChatService()
      defer { chat.disconnect() }
      if twitchFirst { await chat.loadJoinHistory(.twitch("room"), before: join, load: twitch).value }
      await chat.loadJoinHistory(.kick(42), before: join, load: kick).value
      if !twitchFirst { await chat.loadJoinHistory(.twitch("room"), before: join, load: twitch).value }
      XCTAssertEqual(chat.messages.count, 40)
      XCTAssertEqual(chat.messages.last?.timestamp.timeIntervalSince1970 ?? 0, 1699999999.123, accuracy: 0.001)
    }
  }

  func testHistoryRespectsPlayheadAndCannotOutliveSession() async throws {
    let chat = ChatService()
    let now = Date()
    let stamp = Int64(now.timeIntervalSince1970 * 1000)
    let lines = ["@id=1;tmi-sent-ts=\(stamp - 1000) :v!v@h PRIVMSG #room :recent",
                 "@id=2;tmi-sent-ts=\(stamp - 1000) :v!v@h PRIVMSG #other :wrong room",
                 "@id=3;tmi-sent-ts=\(stamp - 7200000) :v!v@h PRIVMSG #room :stale"]
    let load = response(try JSONEncoder().encode(["messages": lines]))
    chat.configureChatSync(enabled: true, delaySeconds: 10)
    await chat.loadJoinHistory(.twitch("room"), before: now, load: load).value
    XCTAssertTrue(chat.messages.isEmpty)
    XCTAssertEqual(chat.syncBuffer.map(\.message.text), ["recent"])
    let stale = chat.loadJoinHistory(.twitch("room"), before: now, load: load)
    chat.disconnect()
    await stale.value
    XCTAssertTrue(chat.messages.isEmpty)
    XCTAssertTrue(chat.syncBuffer.isEmpty)
  }

  func testBusyChatIncludesPendingAndDelayedLiveLines() async throws {
    let chat = ChatService()
    defer { chat.disconnect() }
    let line = try XCTUnwrap(ChatMessage(ircLine: ":v!v@h PRIVMSG #room :live"))
    chat.enqueue([line])
    chat.appendFlushScheduled = true
    chat.enqueue(Array(repeating: line, count: 9))
    chat.configureChatSync(enabled: true, delaySeconds: 10)
    chat.enqueue(Array(repeating: line, count: 10))
    XCTAssertEqual(chat.pendingAppends.count, 9)
    XCTAssertEqual(chat.syncBuffer.count, 10)
    let history = ["@id=old;tmi-sent-ts=1699999900000 :v!v@h PRIVMSG #room :old"]
    let load = response(try JSONEncoder().encode(["messages": history]))
    await chat.loadJoinHistory(.twitch("room"), before: join, load: load).value
    XCTAssertEqual(chat.messages.map(\.text), ["live"])
  }

  func testSettledPreviewReusesOneRequestAndLateHistoryDoesNotDisplaceBusyChat() async throws {
    let chat = ChatService()
    defer { chat.disconnect() }
    let now = Date()
    let stamp = Int64(now.timeIntervalSince1970 * 1000) - 1500
    let lines = (0..<20).map { "@id=\($0);tmi-sent-ts=\(stamp + Int64($0)) :v!v@h PRIVMSG #warm :msg-\($0)" }
    let data = try JSONEncoder().encode(["messages": lines])
    ChatService.warmHistory(.twitch("warm"), load: response(data))
    await chat.loadJoinHistory(.twitch("warm")) { _ in
      XCTFail("The preview request should be reused")
      throw URLError(.badURL)
    }.value
    XCTAssertEqual(chat.messages.count, 20)
    XCTAssertEqual(chat.smoothedMessageRate, 0)
    chat.disconnect()
    let burst = (0..<500).map { ":v!v@h PRIVMSG #warm :new-\($0)" }
    await chat.handle(burst.joined(separator: "\r\n"))
    let live = chat.messages.map(\.id)
    await chat.loadJoinHistory(.twitch("warm"), load: response(data)).value
    XCTAssertEqual(chat.messages.map(\.id), live)
  }
}
