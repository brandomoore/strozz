import Foundation
import OSLog

extension ChatService {
  nonisolated static let joinHistoryLimit = 20

  enum HistoryRoom: Equatable, Sendable {
    case twitch(String)
    case kick(Int)

    func request(before: Date) throws -> URLRequest {
      let url: URL?
      switch self {
      case .twitch(let login):
        guard login.range(of: #"^[a-z0-9_]{1,25}$"#, options: .regularExpression) != nil else {
          throw URLError(.badURL)
        }
        let cutoff = Int64(before.timeIntervalSince1970 * 1000)
        url = URL(string: "https://recent-messages.robotty.de/api/v2/recent-messages/\(login)"
          + "?limit=\(ChatService.joinHistoryLimit)&before=\(cutoff)&hide_moderated_messages=true&hide_moderation_messages=true")
      case .kick(let id):
        url = URL(string: "https://kick.com/api/v2/channels/\(id)/messages")
      }
      guard let url else { throw URLError(.badURL) }
      var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
      request.httpShouldHandleCookies = false
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      if case .kick = self { request.allHTTPHeaderFields = KickPlaybackService.headers }
      return request
    }

    func fetch(before: Date, load: NetworkClient.DataLoader) async throws -> Data {
      let (data, response) = try await load(request(before: before))
      guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_048_576 else {
        throw URLError(.badServerResponse)
      }
      return data
    }
  }

  // One short-lived, raw response for the settled preview. No speculative chat
  // connections, tokenization, image loads or per-card caches.
  private static var previewHistory: (room: HistoryRoom, kickSlug: String?, time: Date, task: Task<Data, Error>)?

  static func warmedKickRoom(slug: String) -> HistoryRoom? {
    guard let previewHistory, previewHistory.kickSlug == slug,
      Date().timeIntervalSince(previewHistory.time) < 5 else { return nil }
    return previewHistory.room
  }

  static func warmHistory(_ room: HistoryRoom, kickSlug: String? = nil,
                          load: @escaping NetworkClient.DataLoader = { try await NetworkClient.api.data(for: $0) }) {
    let now = Date()
    if let previewHistory, previewHistory.room == room, now.timeIntervalSince(previewHistory.time) < 5 { return }
    previewHistory?.task.cancel()
    let task = Task(priority: .utility) { try await room.fetch(before: now, load: load) }
    previewHistory = (room, kickSlug, now, task)
    Task {
      do { try await Task.sleep(for: .seconds(5)) } catch { return }
      if previewHistory?.time == now {
        previewHistory?.task.cancel()
        previewHistory = nil
      }
    }
  }

  private var needsJoinHistory: Bool {
    // A merged channel's scrollback isn't a burst of live traffic.
    var remaining = Self.joinHistoryLimit
    for batch in [messages, pendingAppends] {
      for message in batch where !message.isJoinHistory {
        remaining -= 1
        if remaining == 0 { return false }
      }
    }
    return syncBuffer.lazy.filter { !$0.message.isJoinHistory }.prefix(remaining).count < remaining
  }

  func loadJoinHistory(_ room: HistoryRoom, before: Date = Date(),
                       load: @escaping NetworkClient.DataLoader = { try await NetworkClient.api.data(for: $0) }
  ) -> Task<Void, Never> {
    let session = sessionID
    let warm = Self.previewHistory.flatMap { entry in
      entry.room == room && before.timeIntervalSince(entry.time) < 5 ? entry.task : nil
    }
    if warm != nil { Self.previewHistory = nil }
    return Task { [weak self] in
      do {
        try Task.checkCancellation()
        let data: Data
        if let warm, case .success(let cached) = await warm.result { data = cached }
        else {
          try Task.checkCancellation()
          data = try await room.fetch(before: before, load: load)
        }
        guard let self, !Task.isCancelled, session == sessionID, needsJoinHistory else { return }
        let tokenized: [ChatMessage]
        switch room {
        case .twitch(let login):
          tokenized = try await ingestPipeline.twitchHistory(data, login: login)
        case .kick(let id):
          let entries = try await Self.kickHistory(data, channelID: id, before: before)
          guard !Task.isCancelled, session == sessionID, needsJoinHistory else { return }
          let lines = await ingestPipeline.tokenize(entries.map(\.message))
          guard !Task.isCancelled, session == sessionID, needsJoinHistory else { return }
          // Claim IDs only when inserting, so a discarded response can't suppress live lines.
          insertJoinHistory(filterAndRememberKickMessages(zip(entries, lines).map {
            KickEntry(id: $0.0.id, message: $0.1)
          }))
          return
        }
        guard !Task.isCancelled, session == sessionID, needsJoinHistory else { return }
        // Live messages can arrive during either await, including into a delayed chat.
        var seen = Set(messages.compactMap(\.twitchMessageID))
        seen.formUnion(pendingAppends.compactMap(\.twitchMessageID))
        seen.formUnion(syncBuffer.compactMap(\.message.twitchMessageID))
        let fresh = tokenized.filter { message in
          guard message.timestamp <= before, before.timeIntervalSince(message.timestamp) <= 3600 else { return false }
          guard let id = message.twitchMessageID else { return true }
          guard seen.insert(id).inserted else { return false }
          twitchHistoryIDs.insert(id)
          return true
        }

        insertJoinHistory(fresh)
      } catch {
        guard !Task.isCancelled else { return }
        Logger(subsystem: "com.thatcube.Strozz", category: "Chat")
          .debug("Recent chat unavailable; continuing live only (code \((error as NSError).code))")
      }
    }
  }

  private func insertJoinHistory(_ history: [ChatMessage]) {
    var history = history
    for index in history.indices { history[index].isJoinHistory = true }
    let cutoff = chatSyncEnabled && chatSyncDelaySeconds >= chatSyncMinDelaySeconds
      ? Date().addingTimeInterval(-chatSyncDelaySeconds) : Date.distantFuture
    let visible = history.filter { $0.timestamp <= cutoff }
    if !visible.isEmpty {
      // Insert scrollback in one update without counting it as a burst of live traffic.
      messages = Array((visible + messages).sorted { $0.timestamp < $1.timestamp }.suffix(maxBufferedMessages))
    }
    let delayed = history.filter { $0.timestamp > cutoff }
    if !delayed.isEmpty { enqueue(delayed) }
  }
}
