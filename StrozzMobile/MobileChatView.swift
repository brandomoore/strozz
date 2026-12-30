import SwiftUI

struct MobileChatView: View, Equatable {
  let service: ChatService
  let channel: String
  var platform: LivePlatform = .twitch
  var creatorSession: CreatorLiveSession? = nil
  let composer: MobileChatComposerState
  let scroll: MobileChatScrollState
  var rewards: MobileChatRewardsSummary? = nil
  var isActive = true
  var isManipulating = false
  @Environment(\.themePalette) private var palette
  @Environment(TwitchAuthSession.self) private var auth
  @Environment(TwitchAccountSync.self) private var sync: TwitchAccountSync?
  @Environment(\.scenePhase) private var scenePhase
  @State private var showAccount = false
  @State private var showSettings = false
  @State private var showEmotes = false
  @State private var pausedMessages: [ChatMessage]?

  private var updatesActive: Bool { isActive && !isManipulating && scenePhase == .active }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.service === rhs.service && lhs.channel == rhs.channel && lhs.platform == rhs.platform
      && lhs.creatorSession === rhs.creatorSession && lhs.composer === rhs.composer
      && lhs.scroll === rhs.scroll && lhs.rewards == rhs.rewards
      && lhs.isActive == rhs.isActive && lhs.isManipulating == rhs.isManipulating
  }

  var body: some View {
    VStack(spacing: 0) {
      if platform == .kick ? !service.kickIsConnected : !service.isConnected {
        Text(platform == .kick ? service.kickStatusMessage ?? "Connecting..." : "Connecting...")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
      }
      MobileChatTimeline(messages: updatesActive ? service.messages : (pausedMessages ?? service.messages), emoteURLs: service.emoteURLs,
                         badgeURLs: service.badgeURLs, cheermotes: service.cheermotes,
                         viewerLogin: auth.userLogin, viewerDisplayName: auth.userDisplayName, scroll: scroll,
                         animationsActive: isActive && !isManipulating)
      Divider()
      if platform == .twitch, auth.isAuthenticated, sync?.isRestoringAccount != true {
        MobileChatComposer(channel: channel, onSettings: { showSettings = true }, rewards: rewards,
          composer: composer, onEmotes: { showEmotes = true })
      } else {
        HStack {
          if let rewards { MobileChatRewardsButton(summary: rewards) }
          if platform != .twitch {
            Text("\(platform.title) chat is read-only.").font(.caption).foregroundStyle(.secondary)
          } else if sync?.isRestoringAccount == true {
            TwitchAccountLoadingView()
          } else {
            Button("Sign in to chat") { showAccount = true }
          }
          Spacer()
          MobileEmoteMenuButton { showEmotes = true }
          Button { showSettings = true } label: {
            Icon(glyph: .dots, size: 22).frame(width: 44, height: 44)
          }
          .accessibilityLabel("Chat settings")
          .accessibilityIdentifier("mobile-chat-settings")
        }
        .padding(.leading, rewards == nil ? 12 : 8)
        .padding(.trailing, 12)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("mobile-chat-panel")
    .background(palette.chatSideSurface, ignoresSafeAreaEdges: [])
    .onChange(of: updatesActive, initial: true) { _, active in
      pausedMessages = active ? nil : service.messages
    }
    .sheet(isPresented: $showAccount) {
      NavigationStack {
        MobileAccountView()
          .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showAccount = false } } }
      }
    }
    .sheet(isPresented: $showSettings) {
      NavigationStack {
        MobileChatSettingsView(channel: channel, service: service, creatorSession: creatorSession)
          .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } } }
      }
      .environment(\.themePalette, palette)
    }
    .sheet(isPresented: $showEmotes) {
      MobileChannelEmoteMenu(channel: channel, service: service, composer: composer)
        .environment(\.themePalette, palette)
    }
  }
}

@MainActor
@Observable
final class MobileChatScrollState {
  var position = ScrollPosition(edge: .bottom)
  private(set) var followsLatest = true
  private var isUserScrolling = false
  private var isAtBottom = true

  func phaseChanged(_ phase: ScrollPhase) {
    if phase == .interacting {
      isUserScrolling = true
      followsLatest = false
    } else if phase == .idle && isUserScrolling {
      isUserScrolling = false
      followsLatest = isAtBottom
    }
  }

  func geometryChanged(distanceFromBottom: CGFloat, sizeChanged: Bool) {
    isAtBottom = distanceFromBottom <= 8
    if sizeChanged && !isAtBottom && followsLatest && !isUserScrolling { jumpToPresent() }
  }

  func messagesChanged() {
    if followsLatest && !isUserScrolling { position.scrollTo(edge: .bottom) }
  }

  func jumpToPresent() {
    isUserScrolling = false
    followsLatest = true
    position.scrollTo(edge: .bottom)
  }
}

struct MobileChatTimeline: View {
  let messages: [ChatMessage]
  var emoteURLs: [String: URL] = [:]
  var badgeURLs: [String: URL] = [:]
  var cheermotes: [Cheermote] = []
  var viewerLogin: String? = nil
  var viewerDisplayName: String? = nil
  @State var scroll = MobileChatScrollState()
  var animationsActive = true
  @State private var inspectedEmote: MobileChatEmote?
  @State private var viewportHeight: CGFloat = 0
  @Environment(\.themePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.scenePhase) private var scenePhase
  @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1
  @AppStorage(PersistenceKey.chatTextSizeValue) private var textSize = MobileChatAppearance.textSize
  @AppStorage(PersistenceKey.chatEmoteAuto) private var emoteAuto = true
  @AppStorage(PersistenceKey.chatEmoteSizeValue) private var emoteSize = MobileChatAppearance.emoteSize
  @AppStorage(PersistenceKey.chatLineHeightValue) private var lineHeight = Double(ChatAppearance.defaultLineHeight)
  @AppStorage(PersistenceKey.chatLetterSpacingValue) private var letterSpacing = 0.0
  @AppStorage(PersistenceKey.chatMessageSpacingValue) private var messageSpacing = MobileChatAppearance.messageSpacing
  @AppStorage(PersistenceKey.chatFontStyle) private var fontStyle = ChatFontStyle.standard.rawValue
  @AppStorage(PersistenceKey.chatAnimatedEmotes) private var animatedEmotes = true
  @AppStorage(PersistenceKey.chatShowBadges) private var showBadges = true
  @AppStorage(PersistenceKey.chatShowPlatformBadges) private var showPlatforms = true
  @AppStorage(PersistenceKey.chatHighlightMentionsEnabled) private var highlights = true
  @AppStorage(PersistenceKey.chatHighlightKeywords) private var keywords = ""

  private struct Geometry: Equatable {
    let contentSize: CGSize
    let viewportSize: CGSize
    let bottomInset: CGFloat
    let distanceFromBottom: CGFloat
  }

  var body: some View {
    @Bindable var scroll = scroll
    let highlightWords = ChatHighlightRules.keywords(from: keywords)
    let resolvedEmoteSize = emoteAuto ? MobileChatAppearance.autoEmoteSize(text: textSize) : emoteSize
    ScrollView {
      // Chat has bounded history. Exact row heights avoid lazy height estimates
      // drifting or looping when long messages wrap, emotes load, or history trims.
      VStack(alignment: .leading, spacing: messageSpacing * typeScale) {
        ForEach(messages) { message in
          let highlighted = highlights && ChatHighlightRules.matches(message, viewerLogin: viewerLogin,
            viewerDisplayName: viewerDisplayName, keywords: highlightWords)
          MobileVisibleChatRow(
            animationsActive: animationsActive && scenePhase == .active,
            viewportHeight: viewportHeight
          ) {
            MobileChatMessageRow(message: message, emoteURLs: emoteURLs,
              badgeURLs: badgeURLs, cheermotes: cheermotes,
              textSize: textSize * typeScale, emoteSize: resolvedEmoteSize * typeScale,
              lineHeight: lineHeight * typeScale, letterSpacing: letterSpacing * typeScale,
              animatedEmotes: animatedEmotes && !reduceMotion,
              fontStyle: ChatFontStyle(rawValue: fontStyle) ?? .standard,
              showBadges: showBadges, showPlatforms: showPlatforms, highlighted: highlighted,
              inspectedEmote: $inspectedEmote)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(
              message.id == messages.last?.id ? "mobile-chat-latest-message" : "mobile-chat-message"
            )
          }
        }
      }
      .padding(12)
    }
    .defaultScrollAnchor(.bottom)
    .scrollPosition($scroll.position)
    .scrollDismissesKeyboard(.interactively)
    .onScrollPhaseChange { _, phase in scroll.phaseChanged(phase) }
    .onScrollGeometryChange(for: Geometry.self) { geometry in
      Geometry(contentSize: geometry.contentSize, viewportSize: geometry.containerSize,
               bottomInset: geometry.contentInsets.bottom,
               distanceFromBottom: geometry.contentSize.height + geometry.contentInsets.bottom
                 - geometry.contentOffset.y - geometry.containerSize.height)
    } action: { old, new in
      if viewportHeight != new.viewportSize.height { viewportHeight = new.viewportSize.height }
      scroll.geometryChanged(distanceFromBottom: new.distanceFromBottom,
        sizeChanged: old.contentSize != new.contentSize || old.viewportSize != new.viewportSize
          || old.bottomInset != new.bottomInset)
    }
    .onChange(of: messages.last?.id) { _, _ in scroll.messagesChanged() }
    .accessibilityIdentifier("mobile-chat-timeline")
    .mask {
      MobileChatTopFade(enabled: !reduceTransparency && contrast != .increased)
    }
    .overlay(alignment: .bottom) {
      // A conditional scroll inset can reenter layout during a jump.
      MobileChatJumpButton(scroll: scroll)
        .padding(12)
    }
    .sheet(item: $inspectedEmote) { emote in
      MobileEmoteDetailView(emote: emote)
        .environment(\.themePalette, palette)
    }
  }
}

private struct MobileChatMessageRow: View {
  let message: ChatMessage
  let emoteURLs: [String: URL]
  let badgeURLs: [String: URL]
  let cheermotes: [Cheermote]
  let textSize: CGFloat
  let emoteSize: CGFloat
  let lineHeight: CGFloat
  let letterSpacing: CGFloat
  let animatedEmotes: Bool
  let fontStyle: ChatFontStyle
  let showBadges: Bool
  let showPlatforms: Bool
  let highlighted: Bool
  @Binding var inspectedEmote: MobileChatEmote?
  @Environment(\.themePalette) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let notice = message.systemMessage {
        Text(notice).font(.caption.bold()).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      RichChatLineView(
        message: message,
        nameColor: (message.colorHex.flatMap { Color(twitchHex: $0) }
          ?? palette.chatSidePrimaryText)
          .chatReadable(onSurface: palette.chatSideSurface, minRatio: 4.5),
        globalEmoteURLs: emoteURLs, badgeURLs: badgeURLs, cheermotes: cheermotes,
        textSize: textSize, emoteSize: emoteSize,
        lineHeight: lineHeight, letterSpacing: letterSpacing,
        animatedEmotes: animatedEmotes, fontStyle: fontStyle,
        showBadges: showBadges, showPlatformBadges: showPlatforms,
        bodyColorOverride: palette.chatSidePrimaryText, wrapsOversizedTokens: true,
        onInspectEmote: { name, url in
          inspectedEmote = MobileChatEmote(name: name, url: url)
        }, scalesCustomFont: false)
    }
    .padding(.horizontal, highlighted ? 8 : 0)
    .padding(.vertical, highlighted ? 6 : 0)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      if highlighted {
        RoundedRectangle(cornerRadius: 8).fill(palette.chatMentionSurface)
          .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(palette.chatMentionBorder, lineWidth: 1)
          }
      }
    }
  }
}

private struct MobileVisibleChatRow<Content: View>: View {
  let animationsActive: Bool
  let viewportHeight: CGFloat
  @ViewBuilder let content: Content
  @State private var visible = false

  var body: some View {
    content
      .environment(\.chatAnimationsActive, animationsActive && visible)
      .onGeometryChange(for: Bool.self) { geometry in
        let frame = geometry.frame(in: .scrollView(axis: .vertical))
        return viewportHeight > 0 && frame.maxY > 0 && frame.minY < viewportHeight
      } action: { visible = $0 }
  }
}

struct MobileChatTopFade: View {
  var enabled = true
  static let height: CGFloat = 48

  var body: some View {
    // Only alpha matters in this viewport mask; it never changes the scroll insets.
    VStack(spacing: 0) {
      LinearGradient(stops: [
        .init(color: enabled ? .clear : .black, location: 0),
        .init(color: enabled ? .clear : .black, location: 0.12),
        .init(color: .black.opacity(enabled ? 0.2 : 1), location: 0.4),
        .init(color: .black.opacity(enabled ? 0.7 : 1), location: 0.75),
        .init(color: .black, location: 1),
      ], startPoint: .top, endPoint: .bottom)
        .frame(height: Self.height)
      Rectangle().fill(.black)
    }
  }
}

private struct MobileChatJumpButton: View {
  let scroll: MobileChatScrollState
  @Environment(\.themePalette) private var palette

  var body: some View {
    if !scroll.followsLatest {
      Button("Jump to present", action: scroll.jumpToPresent)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(palette.chatSidePrimaryText)
        .modifier(MobileChatJumpButtonAppearance())
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .accessibilityIdentifier("mobile-chat-jump-to-present")
    }
  }
}

private struct MobileChatJumpButtonAppearance: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.themePalette) private var palette

  func body(content: Content) -> some View {
    if #available(iOS 26.0, *), !reduceTransparency {
      content.buttonStyle(.glass)
    } else {
      content.buttonStyle(.bordered).tint(palette.chatSidePrimaryText)
    }
  }
}

struct MobileChatComposer: View {
  let channel: String
  let onSettings: () -> Void
  var rewards: MobileChatRewardsSummary? = nil
  @Environment(TwitchAuthSession.self) private var auth
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  let composer: MobileChatComposerState
  var onEmotes: (() -> Void)? = nil

  var body: some View {
    @Bindable var composer = composer
    VStack(alignment: .leading, spacing: 6) {
      if let errorMessage = composer.errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.secondary) }
      MobileChatComposerInput(text: $composer.text, sending: composer.sending,
        onSend: { Task { await composer.send { try await auth.sendChatMessage($0, toChannel: channel) } } },
        onSettings: onSettings,
        reduceTransparency: reduceTransparency, rewards: rewards,
        selection: $composer.selection, onEmotes: onEmotes)
      if composer.text.count > 500 { Text("Messages can contain up to 500 characters.").font(.caption) }
    }
    .padding(.leading, rewards == nil ? 12 : 8)
    .padding(.trailing, 12)
    .padding(.vertical, 4)
  }
}

@MainActor
@Observable
final class MobileChatComposerState {
  var text = ""
  var selection: NSRange?
  private(set) var sending = false
  private(set) var errorMessage: String?

  @discardableResult
  func insertEmote(_ name: String) -> Bool {
    guard !sending else { return false }
    let range = selection.flatMap { Range($0, in: text) } ?? text.endIndex..<text.endIndex
    let prefix = text[..<range.lowerBound]
    let suffix = text[range.upperBound...]
    let leading = prefix.last.map { $0.isWhitespace ? "" : " " } ?? ""
    let trailing = suffix.first.map { $0.isWhitespace ? "" : " " } ?? " "
    let insertion = leading + name + trailing
    let updated = String(prefix) + insertion + suffix
    guard updated.count <= 500 else {
      errorMessage = String(localized: "Messages can contain up to 500 characters.")
      return false
    }
    text = updated
    selection = NSRange(location: prefix.utf16.count + insertion.utf16.count, length: 0)
    errorMessage = nil
    return true
  }

  func send(_ action: (String) async throws -> Void) async {
    guard !sending else { return }
    guard text.count <= 500 else {
      errorMessage = "Messages can contain up to 500 characters."
      return
    }
    sending = true
    errorMessage = nil
    defer { sending = false }
    do {
      try await action(text)
      text = ""
      selection = nil
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}

struct MobileChatComposerInput: View {
  @Binding var text: String
  let sending: Bool
  let onSend: () -> Void
  let onSettings: () -> Void
  let reduceTransparency: Bool
  var rewards: MobileChatRewardsSummary? = nil
  var selection: Binding<NSRange?>? = nil
  var onEmotes: (() -> Void)? = nil
  @Environment(\.themePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var stacked = false
  @ScaledMetric(relativeTo: .body) private var minimumTypingWidth = 124

  var body: some View {
    let hasDraft = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let canSend = !sending && hasDraft
    let buttons: CGFloat = onEmotes == nil ? 52 : 104
    let points: CGFloat = rewards == nil ? 0 : 80
    let inlineWidth = minimumTypingWidth + 18 + buttons + points
    let layout = stacked ? AnyLayout(VStackLayout(spacing: 0))
      : AnyLayout(HStackLayout(alignment: .bottom, spacing: 8))
    HStack(alignment: .bottom, spacing: 8) {
      if let rewards, !stacked { MobileChatRewardsButton(summary: rewards) }
      layout {
        MobileChatTextInput(text: $text, sending: sending, onSend: onSend, selection: selection)
          .overlay(alignment: .topLeading) {
            if text.isEmpty {
              Text("Send a message")
                .font(.body)
                .foregroundStyle(.secondary)
                .padding(.top, 10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
          }
          .padding(.leading, 14)
          .padding(.trailing, stacked ? 14 : 0)
        HStack(spacing: stacked ? 0 : 8) {
          if stacked {
            if let rewards { MobileChatRewardsButton(summary: rewards).padding(.leading, 8) }
            Spacer(minLength: 0)
          }
          if let onEmotes {
            MobileEmoteMenuButton(action: onEmotes)
              .disabled(sending)
          }
          sendButton(hasDraft: hasDraft, canSend: canSend)
        }
      }
      .padding(.leading, 4)
      .background { MobileChatComposerSurface(reduceTransparency: reduceTransparency) }
      .overlay {
        RoundedRectangle(cornerRadius: 22, style: .circular)
          .strokeBorder(palette.chromeOpaqueBorder, lineWidth: 0.5)
          .allowsHitTesting(false)
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("mobile-chat-composer")
    }
    .frame(maxWidth: .infinity)
    .onGeometryChange(for: Bool.self) { geometry in
      geometry.size.width < inlineWidth
    } action: { stacked = $0 }
  }

  private func sendButton(hasDraft: Bool, canSend: Bool) -> some View {
    Button(action: hasDraft ? onSend : onSettings) {
      ZStack {
        Circle().fill(palette.chatSidePrimaryText.opacity(canSend ? 1 : 0.08))
          .frame(width: 36, height: 36)
        Icon(glyph: hasDraft ? .arrowUp : .dots, size: 20)
          .foregroundStyle(canSend ? palette.chatSideSurface : palette.chatSidePrimaryText)
          .opacity(sending ? 0 : 1)
        if sending {
          ProgressView()
            .tint(palette.chatSidePrimaryText)
            .controlSize(.small)
        }
      }
      .frame(width: 44, height: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(hasDraft ? Text("Send message") : Text("Chat settings"))
    .accessibilityValue(sending ? Text("Sending") : Text(""))
    .accessibilityIdentifier(hasDraft ? "mobile-chat-send" : "mobile-chat-settings")
    .disabled(sending)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: hasDraft)
  }
}

private struct MobileChatComposerSurface: View {
  let reduceTransparency: Bool
  @Environment(\.themePalette) private var palette

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 22, style: .circular)
    if reduceTransparency {
      shape.fill(palette.chromeOpaqueSurface)
    } else if #available(iOS 26.0, *) {
      shape.fill(.clear).glassEffect(.regular, in: shape)
    } else {
      shape.fill(.thinMaterial)
    }
  }
}
