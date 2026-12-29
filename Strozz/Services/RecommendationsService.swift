import Foundation
import Observation

struct DirectorySocials: Decodable {
    struct Link: Decodable { let url: String? }
    let socialMedias: [Link]?

    func apply(to channel: inout FollowedChannel) {
        let urls = socialMedias?.compactMap(\.url) ?? []
        let kick = Set(urls.compactMap(CreatorSourceResolver.kickTarget))
        let youtube = Set(urls.compactMap(CreatorSourceResolver.youtubeTarget))
        if kick.count == 1 { channel.kickTarget = kick.first }
        if kick.count > 1 { return }
        if youtube.count == 1 { channel.youtubeTarget = youtube.first }
    }
}

/// Anonymous live discovery for Home, sharing Browse's provider handling and
/// confirmed creator identities rather than maintaining a Twitch-only pool.
@MainActor
@Observable
final class RecommendationsService {
    private var storedChannels: [FollowedChannel] = []
    private(set) var channels: [FollowedChannel] {
        get { StreamPlatformPreferences.shared.selection.filter(storedChannels) }
        set { storedChannels = newValue }
    }
    var categories: [TwitchCategory] { browse.categories }
    private(set) var isLoading = false
    private var loadedSelection: StreamPlatforms?
    var hasLoadedStreams: Bool { loadedSelection == StreamPlatformPreferences.shared.selection }
    var communityCandidates: [FollowedChannel] {
        hasLoadedStreams && !isLoading && browse.streamsErrorMessage == nil ? channels : []
    }
    private var requestSelection = StreamPlatforms.both
    private var storedErrorMessage: String?
    private(set) var errorMessage: String? {
        get { requestSelection == StreamPlatformPreferences.shared.selection ? storedErrorMessage : nil }
        set { storedErrorMessage = newValue }
    }
    private(set) var lastUpdatedAt: Date?
    private let browse: BrowseService
    private let avatarPrewarmer = FollowedChannelsAvatarPrewarmer()
    private var refreshID = UUID()
    private var language: String?

    init(creatorLinks: [String: String]? = nil,
         loadData: @escaping NetworkClient.DataLoader = { try await NetworkClient.api.data(for: $0) }) {
        browse = BrowseService(creatorLinks: creatorLinks, loadData: loadData)
    }

    func refresh() async {
        let selection = StreamPlatformPreferences.shared.selection
        requestSelection = selection
        let request = UUID()
        refreshID = request
        let currentLanguage = StreamLanguagePreference.current()
        if language != currentLanguage { channels = []; loadedSelection = nil }
        language = currentLanguage
        isLoading = true
        errorMessage = nil
        defer {
            if refreshID == request {
                isLoading = false
                lastUpdatedAt = Date()
            }
        }

        async let streams: Void = browse.loadStreams(filter: .all)
        async let games: Void = browse.loadCategories(filter: .all)
        await streams
        guard !Task.isCancelled, refreshID == request,
              StreamPlatformPreferences.shared.selection == selection else { return }
        channels = KickUnifiedFeed.sortedByViewers(browse.categoryStreams)
        loadedSelection = selection
        avatarPrewarmer.prewarm(channels)
        if await browse.enrichMatchingKickProfiles(), refreshID == request,
           !Task.isCancelled, StreamPlatformPreferences.shared.selection == selection {
            channels = KickUnifiedFeed.sortedByViewers(browse.categoryStreams)
        }
        await games
        guard !Task.isCancelled, refreshID == request,
              StreamPlatformPreferences.shared.selection == selection else { return }
        let failures = [browse.streamsErrorMessage, browse.categoryErrorMessage].compactMap { $0 }
        errorMessage = failures.isEmpty ? nil : Array(Set(failures)).sorted().joined(separator: "\n")
    }

    // MARK: - GQL: Recommended Channels (top live streams)

    /// Fetches the most-viewed live channels in viewer-count order, with the
    /// viewer's language filter applied server-side. Twitch's `streams`
    /// connection caps `first` at 30 per request, and paginating past that
    /// requires an integrity token the anonymous public client can't mint — so
    /// this is the full ranked page for the chosen language. "Top streams" then
    /// only hides channels the viewer marked "Not interested".
    nonisolated static func fetchRecommendedChannels(limit: Int,
        loadData: NetworkClient.DataLoader = { try await NetworkClient.api.data(for: $0) }
    ) async throws -> [FollowedChannel] {
        struct StreamNode: Decodable {
            let isEncrypted: Bool?
            let id: String?
            let title: String?
            let viewersCount: Int?
            let isMature: Bool?
            let previewImageURL: String?
            let broadcaster: Broadcaster?
            let game: Game?

            struct Broadcaster: Decodable {
                let channel: DirectorySocials?
                let login: String?
                let displayName: String?
                let profileImageURL: String?
            }

            struct Game: Decodable {
                let displayName: String?
            }
        }
        struct StreamEdge: Decodable { let node: StreamNode? }
        struct StreamsConn: Decodable { let edges: [StreamEdge]? }
        struct GQLData: Decodable { let streams: StreamsConn? }
        struct GQLEnvelope: Decodable { let data: GQLData? }

        // `broadcasterLanguages` is a GQL enum (e.g. EN), not a string, so it
        // is taken from a whitelisted token below — never interpolated from raw
        // input. When the viewer chooses "All", the option is omitted entirely.
        let languageOption: String
        if let token = StreamLanguagePreference.currentToken() {
          languageOption = ", broadcasterLanguages: [\(token)]"
        } else {
          languageOption = ""
        }
        let query = """
            query RecommendedStreams($first: Int!) {
              streams(first: $first, options: {sort: VIEWER_COUNT\(languageOption)}) {
                edges {
                  node {
                    id
                    title
                    viewersCount
                    isMature
                    isEncrypted
                    previewImageURL(width: 640, height: 360)
                    broadcaster {
                      channel { socialMedias { url } }
                      login
                      displayName
                      profileImageURL(width: 70)
                    }
                    game {
                      displayName
                    }
                  }
                }
              }
            }
            """

        var request = TwitchAPIClient.graphQLRequest(userAgent: TwitchConfig.apiUserAgent)
        request.httpBody = try JSONSerialization.data(
            withJSONObject: TwitchAPIClient.graphQLBody(query: query, variables: ["first": limit]))
        let (data, response) = try await loadData(request)
        let responseData = try TwitchAPIClient.validatedData(data, response)
        let decoded = try TwitchAPIClient.decode(GQLEnvelope.self, from: responseData)
        guard let edges = decoded.data?.streams?.edges else { throw URLError(.badServerResponse) }

        return edges.compactMap { edge -> FollowedChannel? in
            guard let node = edge.node,
                  let broadcaster = node.broadcaster,
                  let login = broadcaster.login?.trimmingCharacters(in: .whitespaces),
                  !login.isEmpty
            else { return nil }

            let streamID = node.id ?? UUID().uuidString
            let displayName = broadcaster.displayName?.trimmingCharacters(in: .whitespaces) ?? login
            let title = node.title?.trimmingCharacters(in: .whitespaces) ?? "Live now"
            let gameName = node.game?.displayName?.trimmingCharacters(in: .whitespaces) ?? "Live"
            let previewURL = node.previewImageURL.flatMap { URL(string: $0) }
            let profileURL = broadcaster.profileImageURL.flatMap { URL(string: $0) }

            var channel = FollowedChannel(
                id: streamID,
                login: login,
                displayName: displayName,
                title: title,
                gameName: gameName,
                viewerCount: node.viewersCount,
                thumbnailURL: previewURL,
                profileImageURL: profileURL,
                isLive: true,
                isMature: node.isMature ?? false,
                isEncrypted: node.isEncrypted == true
            )
            broadcaster.channel?.apply(to: &channel)
            return channel
        }
    }

}
