import SwiftUI

/// Shared layout constants for the Home tab's horizontal rails.
struct HomeRailStyle {
  var focusHorizontalInset: CGFloat
  var focusVerticalInset: CGFloat
  var cardCornerRadius: CGFloat
  var mediaCornerRadius: CGFloat

  var railShadowClearance: CGFloat { CardMetrics.railShadowClearance }
  var railClearanceOffset: CGFloat { CardMetrics.railClearanceOffset }

  /// Builds the `.rail` card layout for a given width's metrics, matching the
  /// inline `.rail(...)` HomeView used at every card-render site.
  func cardLayout(for rail: ChannelRailMetrics) -> StreamChannelCard.Layout {
    .rail(
      mediaWidth: rail.mediaWidth,
      mediaHeight: rail.mediaHeight,
      focusHorizontalInset: focusHorizontalInset,
      focusVerticalInset: focusVerticalInset,
      cardCornerRadius: cardCornerRadius,
      mediaCornerRadius: mediaCornerRadius
    )
  }
}

struct HomeRailTitle: View {
  let title: Text
  let isLoading: Bool

  var body: some View {
    HStack(spacing: 6) {
      title
        .font(.system(size: 32, weight: .bold))
        .accessibilityAddTraits(.isHeader)
      if isLoading {
        ProgressView()
          .fixedSize()
          .scaleEffect(0.85)
      }
    }
  }
}

/// Plozz-style horizontal rail: the rail itself remains clipped so tvOS keeps
/// correct first/last-card scroll positions, while in-clip padding preserves the
/// focused card's halo and shadow.
struct HomeRailScrollView<Content: View>: View {
  let rail: ChannelRailMetrics
  let style: HomeRailStyle
  let content: Content

  init(
    rail: ChannelRailMetrics,
    style: HomeRailStyle,
    @ViewBuilder content: () -> Content
  ) {
    self.rail = rail
    self.style = style
    self.content = content()
  }

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: rail.spacing) {
        content
      }
      .padding(.horizontal, AppLayout.horizontalPadding)
      .padding(.vertical, style.railShadowClearance)
    }
    .padding(.horizontal, -AppLayout.horizontalPadding)
    .padding(.vertical, style.railClearanceOffset)
  }
}

struct HomeStreamRailPlaceholder: View {
  let rail: ChannelRailMetrics
  let style: HomeRailStyle
  let isLoading: Bool
  let emptyMessage: LocalizedStringKey

  var body: some View {
    HomeRailScrollView(rail: rail, style: style) {
      ForEach(LoadingSkeleton.channels) { channel in
        StreamChannelCard(channel: channel, isFocused: false,
                          layout: style.cardLayout(for: rail), showsGameName: true)
          .modifier(LoadingSkeletonStyle())
      }
    }
    .opacity(isLoading ? 1 : 0)
    .overlay(alignment: .leading) {
      if !isLoading { Text(emptyMessage).foregroundStyle(.secondary) }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(isLoading ? Text("Loading streams") : Text(emptyMessage))
  }
}
