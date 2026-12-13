import Foundation

struct TwitchCategory: Identifiable, Hashable {
    let sourceID: String
    let platform: LivePlatform
    var id: String { platform == .twitch ? sourceID : "\(platform.rawValue):\(sourceID)" }
    let name: String
    let boxArtURL: URL?
    let viewerCount: Int?
    let isMature: Bool
    private(set) var pairedKickID: String?

    var platformLabel: String {
        pairedKickID != nil ? "Twitch + Kick" : (platform == .kick ? "Kick" : "Twitch")
    }

    // Kick appends its GTA search alias to these titles. Preserve edition and
    // sequel qualifiers; a partial title isn't evidence of a shared category.
    static func lookupName(_ name: String) -> String {
        let title = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if title.lowercased().hasPrefix("grand theft auto "), title.lowercased().hasSuffix(" (gta)") {
            return String(title.dropLast(6))
        }
        return title
    }

    func matches(_ title: String) -> Bool {
        Self.lookupName(name).caseInsensitiveCompare(Self.lookupName(title)) == .orderedSame
    }

    static func visible(_ rows: [Self], for selection: StreamPlatforms) -> [Self] {
        guard selection == .both else { return rows.filter { selection.includes($0.platform) } }
        let groups = Dictionary(grouping: rows) { lookupName($0.name).lowercased() }
        var emitted = Set<String>()
        return rows.compactMap { row in
            let key = lookupName(row.name).lowercased()
            guard !key.isEmpty, let pair = groups[key], pair.count == 2,
                  let twitch = pair.first(where: { $0.platform == .twitch }),
                  let kick = pair.first(where: { $0.platform == .kick }) else { return row }
            guard emitted.insert(key).inserted else { return nil }
            var combined = Self(id: twitch.sourceID, name: twitch.name,
                boxArtURL: twitch.boxArtURL ?? kick.boxArtURL,
                viewerCount: twitch.viewerCount.flatMap { t in kick.viewerCount.map { t + $0 } },
                isMature: twitch.isMature || kick.isMature)
            combined.pairedKickID = kick.sourceID
            return combined
        }
    }

    init(
        id: String,
        name: String,
        boxArtURL: URL?,
        viewerCount: Int?,
        isMature: Bool = false,
        platform: LivePlatform = .twitch
    ) {
        self.sourceID = id
        self.platform = platform
        self.name = name
        self.boxArtURL = boxArtURL
        self.viewerCount = viewerCount
        self.isMature = isMature
    }
}
