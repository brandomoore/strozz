import SwiftUI

/// The Home tab's "Top streams" rail — the most-viewed live channels after the
/// language filter and "Not interested" removals. Rank the merged rows here
/// so late viewer updates invalidate this rail rather than the entire Home tab.
struct HomeTopStreamsSection: View {
  let channels: [FollowedChannel]
  var waitingForRoster = false
  let rail: ChannelRailMetrics
  let style: HomeRailStyle
  let onWatch: (FollowedChannel) -> Void
  let onGoToChannel: (FollowedChannel) -> Void
  let onNotInterested: (FollowedChannel) -> Void
  @FocusState.Binding var focusedItemID: String?

  @Environment(AppEnvironment.self) private var environment
  @State private var focusedOrder: [String: Int]?
  private var recommendations: RecommendationsService { environment.recommendations }

  private var rankedChannels: [FollowedChannel] {
    // Keep the remote's target in place while late counts update the badges.
    if let focusedOrder {
      return channels.sorted {
        focusedOrder[$0.channelKey, default: .max] < focusedOrder[$1.channelKey, default: .max]
      }
    }
    return KickUnifiedFeed.sortedByViewers(channels, total: environment.cardViewers.total(for:))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text("Top streams")
          .font(.system(size: 32, weight: .bold))
          .accessibilityAddTraits(.isHeader)

        if recommendations.isLoading {
          ProgressView()
            .scaleEffect(0.85)
        }

        Spacer()
      }

      if channels.isEmpty {
        HomeStreamRailPlaceholder(
          rail: rail, style: style,
          isLoading: waitingForRoster || recommendations.isLoading || recommendations.lastUpdatedAt == nil,
          emptyMessage: "No top streams are available right now.")
      } else {
        let ranked = rankedChannels
        HomeRailScrollView(rail: rail, style: style) {
          ForEach(ranked, id: \.channelKey) { channel in
            HomeRailStreamCard(
              channel: channel,
              itemID: "topstreams-\(channel.channelKey)",
              layout: style.cardLayout(for: rail),
              onWatch: onWatch,
              onGoToChannel: onGoToChannel,
              onNotInterested: onNotInterested,
              onTap: { onWatch(channel) },
              focusedItemID: $focusedItemID
            )
          }
        }
        .onChange(of: focusedItemID?.hasPrefix("topstreams-") == true, initial: true) { _, focused in
          focusedOrder = focused ? Dictionary(zip(ranked.map(\.channelKey), ranked.indices), uniquingKeysWith: min) : nil
        }
      }
    }
  }
}
