import Foundation

/// A channel shown in the Home -> Following carousel.
struct FollowedChannel: Identifiable, Hashable, Sendable {
    let id: String
    let login: String
    let displayName: String
    let title: String
    let gameName: String
    let viewerCount: Int?
    let thumbnailURL: URL?
    let profileImageURL: URL?
    let isLive: Bool
    let isMature: Bool
    var isEncrypted: Bool = false
    var platform: LivePlatform = .twitch
    var language: String? = nil
    var kick: KickChannel?
    var kickTarget: String?

    /// The same streamer's live YouTube presence, when they're a dual-platform
    /// streamer who is currently also live on YouTube. `nil` means "no known
    /// YouTube live presence" — the card then renders Twitch-only as before.
    var youtube: YouTubePresence? = nil
    /// Explicit YouTube link from the provider, not evidence that it is live.
    var youtubeTarget: String?

    init(
        id: String,
        login: String,
        displayName: String,
        title: String,
        gameName: String,
        viewerCount: Int?,
        thumbnailURL: URL?,
        profileImageURL: URL?,
        isLive: Bool,
        isMature: Bool = false,
        isEncrypted: Bool = false
    ) {
        self.id = id
        self.login = login
        self.displayName = displayName
        self.title = title
        self.gameName = gameName
        self.viewerCount = viewerCount
        self.thumbnailURL = thumbnailURL
        self.profileImageURL = profileImageURL
        self.isLive = isLive
        self.isMature = isMature
        self.isEncrypted = isEncrypted
    }
}

extension FollowedChannel {
    var hasUnsupportedLiveProtection: Bool { platform == .twitch && isLive && isEncrypted }

    /// Stable identity for the same channel across pools. `id` is **not**
    /// comparable between them: the follows path carries the Twitch *user* id
    /// while the browse / recommendation / similar-channel GraphQL paths carry
    /// the *stream* id, so one streamer appearing in both (e.g. in Following and
    /// in Popular right now) reads as two different channels. The login is the
    /// only value that identifies them as one, so anything deduping or
    /// preventing duplicates across pools must key on this.
    var channelKey: String {
        Self.channelKey(platform: platform, login: login, fallback: id)
    }

    static func channelKey(platform: LivePlatform, login: String, fallback: String = "") -> String {
        let key = login.isEmpty ? fallback : login.lowercased()
        return platform == .twitch ? key : "\(platform.rawValue):\(key)"
    }

    /// Count the primary provider and any independently confirmed YouTube presence.
    var livePlatformViewerCounts: [PlatformViewerCount] {
        var counts: [PlatformViewerCount] = []
        if isLive, let viewerCount {
            let provider: PlatformViewerCount.Platform = switch platform {
            case .twitch: .twitch
            case .kick: .kick
            case .youtube: .youtube
            }
            counts.append(PlatformViewerCount(platform: provider, count: viewerCount))
        }
        if platform != .youtube, let youtube, youtube.isLive, let youtubeViewers = youtube.viewerCount {
            counts.append(PlatformViewerCount(platform: .youtube, count: youtubeViewers))
        }
        if platform != .kick, let kick, kick.isLive, let count = kick.viewerCount {
            counts.append(PlatformViewerCount(platform: .kick, count: count))
        }
        return counts
    }

    /// The single combined viewers total shown on the card, summed across every
    /// platform the creator is live on, or `nil` when no count is known.
    var combinedViewerCount: Int? {
        livePlatformViewerCounts.combinedViewerTotal
    }
}
