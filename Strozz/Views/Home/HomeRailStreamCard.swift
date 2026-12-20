import SwiftUI

/// Home owns focus restoration. Only the cards gaining or losing focus need
/// to redraw their poster and start or stop the preview.
struct HomeRailStreamCard: View {
  let channel: FollowedChannel
  let itemID: String
  let layout: StreamChannelCard.Layout
  var showsGameName: Bool = true
  var onWatch: ((FollowedChannel) -> Void)? = nil
  var onGoToChannel: ((FollowedChannel) -> Void)? = nil
  var onNotInterested: ((FollowedChannel) -> Void)? = nil
  let onTap: () -> Void
  @FocusState.Binding var focusedItemID: String?

  @FocusState private var isFocused: Bool

  var body: some View {
    StreamChannelCard(
      channel: channel,
      isFocused: isFocused,
      layout: layout,
      showsGameName: showsGameName,
      onWatch: onWatch,
      onGoToChannel: onGoToChannel,
      onNotInterested: onNotInterested
    )
    .contentShape(RoundedRectangle(cornerRadius: layout.cardCornerRadius))
    .focusable(true)
    .focused($isFocused)
    .focused($focusedItemID, equals: itemID)
    .focusEffectDisabled()
    .onTapGesture {
      onTap()
    }
    .modifier(MultiviewCardShortcut(channel: channel))
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier(itemID)
    .zIndex(isFocused ? 2 : 0)
  }
}
