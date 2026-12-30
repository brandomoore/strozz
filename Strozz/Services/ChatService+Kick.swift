import Foundation

/// Experimental Kick live-chat merge path for `ChatService`: resolves a Kick
/// channel slug to its chatroom id, rides Kick's public Pusher WebSocket, and
/// converts `ChatMessageEvent`s into `ChatMessage`s. Entirely separate from the
/// Twitch IRC path and the YouTube poll path; failures degrade gracefully via
/// `kickStatusMessage`.
///
/// Kick fronts its chat on the same Pusher infrastructure the web client uses,
/// so once the chatroom id is known (from the public `/api/v2/channels/<slug>`
/// endpoint) we can subscribe anonymously — no auth token required, mirroring
/// the anonymous Twitch and YouTube reads elsewhere in this service.
extension ChatService {
  func restartKickLoopIfNeeded() {
    stopKickLoop(clearStatus: false)

    guard StreamPlatformPreferences.shared.selection.includesKick, kickMergeEnabled else {
      kickStatusMessage = nil
      return
    }

    let target = kickChannelOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !target.isEmpty else {
      kickStatusMessage = "Enter a Kick handle or channel URL."
      return
    }

    kickStatusMessage = "Resolving Kick channel…"
    kickReceiveTask = Task { [weak self] in
      await self?.runKickLoop(target: target)
    }
  }

  func stopKickLoop(clearStatus: Bool) {
    kickIsConnected = false
    kickReceiveTask?.cancel()
    kickReceiveTask = nil
    kickConnection.cancel()
    kickChatroomID = nil
    kickSubscribedChannel = nil
    kickResolvedSlug = nil
    kickResolvedIsLive = false
    kickViewerCount = nil
    if clearStatus {
      kickStatusMessage = nil
    }
  }

  private func runKickLoop(target: String) async {
    while !Task.isCancelled {
      do {
        if kickChatroomID == nil {
          guard let slug = Self.extractKickSlug(from: target) else {
            kickStatusMessage = "Enter a valid Kick handle or URL."
            try? await Task.sleep(for: .seconds(10))
            continue
          }

          if kickHistoryTask == nil, let room = Self.warmedKickRoom(slug: slug) {
            kickHistoryTask = loadJoinHistory(room)
          }
          let resolved = try await Self.fetchKickChannelInfo(slug: slug)
          guard !Task.isCancelled else { return }
          guard let info = resolved else {
            kickStatusMessage = "No Kick channel found for \(slug)."
            try? await Task.sleep(for: .seconds(10))
            continue
          }

          kickChatroomID = info.chatroomID
          if let id = info.channelID, kickHistoryTask == nil {
            kickHistoryTask = loadJoinHistory(.kick(id))
          }
          kickResolvedSlug = info.slug
          kickResolvedIsLive = info.isLive
          kickViewerCount = info.isLive ? info.viewerCount : nil
          kickStatusMessage = "Connecting to kick.com/\(info.slug)…"
        }

        guard let chatroomID = kickChatroomID else {
          throw KickScrapeError.invalidResponse
        }

        let socketURL = try await KickPlaybackService.chatURL()
        guard !Task.isCancelled else { return }
        kickConnection.connect(to: socketURL)
        kickIsConnected = false
        kickSubscribedChannel = nil

        try await runKickReceive(chatroomID: chatroomID)
      } catch {
        if Task.isCancelled { break }
        kickStatusMessage = "Kick chat unavailable right now."
        kickIsConnected = false
        kickConnection.cancel()
        kickSubscribedChannel = nil

        // Reconnect the Pusher socket with exponential backoff, preserving the
        // resolved chatroom id so reconnects don't re-hit the channel API.
        let delay = kickConnection.nextBackoffDelay()
        try? await Task.sleep(for: .seconds(delay))
      }
    }
  }

  private func runKickReceive(chatroomID: Int) async throws {
    guard let socket = kickConnection.currentTask else { return }

    while !Task.isCancelled {
      let frame = try await socket.receive()
      guard !Task.isCancelled, kickConnection.currentTask === socket else { return }
      kickConnection.resetBackoff()

      let text: String
      switch frame {
      case .string(let string): text = string
      case .data(let data): text = String(decoding: data, as: UTF8.self)
      @unknown default: continue
      }

      try await handleKickFrame(text, chatroomID: chatroomID)

      // A reconnect (or teardown) replaces the socket; stop reading the old one
      // so the next loop iteration receives on the fresh task instead.
      guard kickConnection.currentTask === socket else { return }
    }
  }

  private func handleKickFrame(_ text: String, chatroomID: Int) async throws {
    guard let data = text.data(using: .utf8),
      let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let event = envelope["event"] as? String
    else {
      return
    }

    switch event {
    case "pusher:error":
      throw KickPlaybackService.Failure.chatUnavailable
    case "pusher:connection_established":
      sendKickSubscribe(chatroomID: chatroomID)
    case "pusher:ping":
      kickConnection.send(.string("{\"event\":\"pusher:pong\",\"data\":{}}"))
    case "pusher_internal:subscription_succeeded":
      kickIsConnected = true
      kickStatusMessage = kickConnectedStatus()
    case let event where event.contains("ChatMessageEvent"):
      // Pusher nests the event payload as a JSON-encoded string in `data`.
      guard let payload = envelope["data"] as? String,
        let entry = Self.parseKickMessage(payload)
      else {
        return
      }
      // A live chat message means the channel is active even if it was offline
      // when we resolved it, so promote the status to reflect that.
      if !kickResolvedIsLive {
        kickResolvedIsLive = true
        kickStatusMessage = kickConnectedStatus()
      }
      let fresh = filterAndRememberKickMessages([entry])
      if !fresh.isEmpty { await enqueueTokenized(fresh) }
    default:
      break
    }
  }

  /// Status line shown once subscribed: names the resolved channel (so a wrong
  /// guess is visible) and whether it's live.
  private func kickConnectedStatus() -> String {
    let slug = kickResolvedSlug?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let channelRef = slug.isEmpty ? "Kick chat" : "kick.com/\(slug)"
    if kickResolvedIsLive {
      return "Connected to \(channelRef) — live now."
    }
    return "Connected to \(channelRef) — currently offline."
  }

  private func sendKickSubscribe(chatroomID: Int) {
    let channel = "chatrooms.\(chatroomID).v2"
    let payload = "{\"event\":\"pusher:subscribe\",\"data\":{\"auth\":\"\",\"channel\":\"\(channel)\"}}"
    kickConnection.send(.string(payload))
    kickSubscribedChannel = channel
  }

  struct KickChannelInfo {
    let chatroomID: Int
    var channelID: Int? = nil
    let slug: String
    let username: String
    let isLive: Bool
    /// Concurrent viewers from the `livestream` object, present only while live.
    let viewerCount: Int?
  }

  /// Fetches a Kick channel's public profile: chatroom id (needed to subscribe),
  /// the canonical slug, the display username, and whether it's currently live.
  /// Returns nil for a missing channel (HTTP 404) so callers can try the next
  /// candidate instead of spinning on backoff.
  static func fetchKickChannelInfo(slug: String) async throws -> KickChannelInfo? {
    let channel: KickChannel
    do { channel = try await KickPlaybackService.channel(slug) }
    catch KickPlaybackService.Failure.notFound { return nil }
    guard let id = channel.chatroomID else { throw KickScrapeError.invalidResponse }
    return KickChannelInfo(
      chatroomID: id, channelID: channel.channelID, slug: channel.slug, username: channel.displayName, isLive: channel.isLive,
      viewerCount: channel.viewerCount)
  }

  private static let kickAPIUserAgent =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"

  /// Searches Kick for channels matching `term`, returning their slugs (most
  /// relevant first). Used to find a streamer's Kick channel when their Twitch
  /// profile carries no explicit link and their handles don't line up. Best
  /// effort: returns an empty list on any failure so callers can fall back.
  static func searchKickChannels(term: String, limit: Int = 6) async -> [String] {
    let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
      let url = URL(string: "https://kick.com/api/v2/search/channels?search=\(encoded)")
    else {
      return []
    }

    var request = URLRequest(url: url)
    request.timeoutInterval = 15
    request.setValue(kickAPIUserAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

    guard let (data, response) = try? await URLSession.shared.data(for: request),
      let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
      let root = try? JSONSerialization.jsonObject(with: data)
    else {
      return []
    }

    // The endpoint has shifted shape over time; accept the common variants.
    let items: [[String: Any]]
    if let dict = root as? [String: Any], let arr = dict["data"] as? [[String: Any]] {
      items = arr
    } else if let dict = root as? [String: Any], let arr = dict["channels"] as? [[String: Any]] {
      items = arr
    } else if let arr = root as? [[String: Any]] {
      items = arr
    } else {
      items = []
    }

    var slugs: [String] = []
    for item in items.prefix(limit) {
      let slug = (item["slug"] as? String)
        ?? (item["username"] as? String)
        ?? ((item["user"] as? [String: Any])?["username"] as? String)
      if let slug, !slug.isEmpty, !slugs.contains(slug) { slugs.append(slug) }
    }
    return slugs
  }

  func filterAndRememberKickMessages(_ entries: [KickEntry]) -> [ChatMessage] {
    guard !entries.isEmpty else { return [] }

    var out: [ChatMessage] = []
    for entry in entries {
      guard !kickSeenMessageIDs.contains(entry.id) else { continue }
      kickSeenMessageIDs.insert(entry.id)
      kickSeenMessageOrder.append(entry.id)
      out.append(entry.message)
    }

    let maxSeen = 4000
    if kickSeenMessageOrder.count > maxSeen {
      let overflow = kickSeenMessageOrder.count - maxSeen
      let toRemove = kickSeenMessageOrder.prefix(overflow)
      for id in toRemove {
        kickSeenMessageIDs.remove(id)
      }
      kickSeenMessageOrder.removeFirst(overflow)
    }

    return out
  }

  struct KickEntry: Sendable {
    let id: String
    let message: ChatMessage
  }

  private enum KickScrapeError: LocalizedError {
    case invalidResponse
    case httpFailure(Int)

    var errorDescription: String? {
      switch self {
      case .invalidResponse:
        return "Kick chat response could not be parsed."
      case .httpFailure(let statusCode):
        return "Kick request failed (HTTP \(statusCode))."
      }
    }
  }

  nonisolated private static func parseKickMessage(_ payload: String) -> KickEntry? {
    guard let data = payload.data(using: .utf8),
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return parseKickMessage(root)
  }

  nonisolated static func kickHistory(_ data: Data, channelID: Int, before: Date) async throws -> [KickEntry] {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let payload = root["data"] as? [String: Any],
      let rows = payload["messages"] as? [[String: Any]] else { throw KickScrapeError.invalidResponse }
    let entries = rows.prefix(50).compactMap { row -> KickEntry? in
      guard row["chat_id"] as? Int == channelID, row["deleted_at"] as? String == nil,
        let entry = parseKickMessage(row, history: true), entry.message.timestamp <= before,
        before.timeIntervalSince(entry.message.timestamp) <= 3600 else { return nil }
      return entry
    }
    return Array(entries.prefix(joinHistoryLimit).reversed())
  }

  nonisolated private static func parseKickMessage(_ root: [String: Any], history: Bool = false) -> KickEntry? {
    guard let id = root["id"] as? String,
      let rawContent = root["content"] as? String,
      let sender = root["sender"] as? [String: Any],
      let username = sender["username"] as? String,
      !username.isEmpty
    else {
      return nil
    }

    let identity = sender["identity"] as? [String: Any]
    let color = (identity?["color"] as? String).flatMap { $0.isEmpty ? nil : $0 }

    let parsed = Self.parseKickEmotes(in: rawContent)
    guard !parsed.text.isEmpty else { return nil }

    let timestamp: Date
    if let created = root["created_at"] as? String,
      let date = (try? Date(created, strategy: .iso8601))
        ?? (try? Date(created, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    {
      timestamp = date
    } else {
      guard !history else { return nil }
      timestamp = Date()
    }

    let message = ChatMessage(
      kickAuthor: username,
      colorHex: color,
      text: parsed.text,
      kickEmoteURLs: parsed.emotes,
      timestamp: timestamp
    )
    return KickEntry(id: id, message: message)
  }

  /// Replace Kick's inline `[emote:<id>:<name>]` tokens with the bare `<name>`
  /// so the shared tokenizer can render them, collecting the name→CDN URL map
  /// the renderer uses (`https://files.kick.com/emotes/<id>/fullsize`).
  nonisolated private static func parseKickEmotes(in content: String) -> (text: String, emotes: [String: URL]) {
    guard content.contains("[emote:") else { return (content, [:]) }

    let ns = content as NSString
    let fullRange = NSRange(location: 0, length: ns.length)
    let matches = kickEmoteRegex.matches(in: content, range: fullRange)
    guard !matches.isEmpty else { return (content, [:]) }

    var result = ""
    var emotes: [String: URL] = [:]
    var cursor = 0

    for match in matches {
      let whole = match.range
      if whole.location > cursor {
        result += ns.substring(with: NSRange(location: cursor, length: whole.location - cursor))
      }

      let emoteID = ns.substring(with: match.range(at: 1))
      let name = ns.substring(with: match.range(at: 2))
      result += name
      if let url = URL(string: "https://files.kick.com/emotes/\(emoteID)/fullsize") {
        emotes[name] = url
      }

      cursor = whole.location + whole.length
    }

    if cursor < ns.length {
      result += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
    }

    return (result, emotes)
  }

  nonisolated private static let kickEmoteRegex = try! NSRegularExpression(
    pattern: "\\[emote:(\\d+):([^\\]]+)\\]")

  private static func extractKickSlug(from input: String) -> String? {
    var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    if trimmed.hasPrefix("@") { trimmed.removeFirst() }

    // A bare handle (no scheme, path, or dot) is the slug itself.
    if !trimmed.contains("/"), !trimmed.contains("://"), !trimmed.contains(".") {
      return sanitizeKickSlug(trimmed)
    }

    let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    guard let components = URLComponents(string: normalized),
      let host = components.host?.lowercased(),
      host.contains("kick.com")
    else {
      return sanitizeKickSlug(trimmed)
    }

    let parts = components.path.split(separator: "/").map(String.init)
    guard let first = parts.first else { return nil }
    return sanitizeKickSlug(first)
  }

  private static func sanitizeKickSlug(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let allowed = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
    return trimmed.lowercased()
  }
}
