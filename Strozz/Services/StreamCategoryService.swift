import Foundation

struct StreamCategoryTarget: Hashable {
  let name: String
  let platform: LivePlatform

  init?(channel: FollowedChannel) {
    let name = channel.gameName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, channel.platform != .youtube else { return nil }
    self.name = name
    self.platform = channel.platform
  }
}

struct StreamCategoryService {
  var loadData: NetworkClient.DataLoader = { try await NetworkClient.api.data(for: $0) }

  enum Failure: LocalizedError {
    case unavailable
    var errorDescription: String? {
      String(localized: "This category is no longer available.")
    }
  }

  func resolve(_ target: StreamCategoryTarget) async throws -> TwitchCategory {
    guard let category = try await find(name: target.name, platform: target.platform) else {
      throw Failure.unavailable
    }
    return category
  }

  func find(name: String, platform: LivePlatform) async throws -> TwitchCategory? {
    let title = TwitchCategory.lookupName(name)
    if platform == .kick {
      guard title.count >= 3 else { return nil }
      let matches = try await KickBrowseService.searchCategories(title, load: loadData)
        .filter { $0.matches(title) }
      return matches.count == 1 ? matches.first : nil
    }
    let query = """
      query StreamCategory($name: String!) {
        game(name: $name) { id name displayName boxArtURL(width: 285, height: 380) }
      }
      """
    var request = TwitchAPIClient.graphQLRequest()
    request.httpBody = try JSONSerialization.data(
      withJSONObject: TwitchAPIClient.graphQLBody(query: query, variables: ["name": title]))
    let (data, response) = try await loadData(request)
    let envelope = try TwitchAPIClient.decode(Envelope.self, from: data, response: response)
    guard envelope.errors?.isEmpty != false, let result = envelope.data else {
      throw URLError(.badServerResponse)
    }
    guard let game = result.game, !game.id.isEmpty,
      [game.name, game.displayName].contains(where: {
        $0?.caseInsensitiveCompare(title) == .orderedSame
      }) else { return nil }
    return TwitchCategory(id: game.id, name: game.displayName ?? game.name,
      boxArtURL: game.boxArtURL.flatMap(URL.init(string:)), viewerCount: nil)
  }

  private struct Envelope: Decodable {
    let data: ResultData?
    let errors: [GraphQLError]?
  }
  private struct GraphQLError: Decodable { let message: String }
  private struct ResultData: Decodable { let game: Game? }
  private struct Game: Decodable {
    let id: String
    let name: String
    let displayName: String?
    let boxArtURL: String?
  }
}
