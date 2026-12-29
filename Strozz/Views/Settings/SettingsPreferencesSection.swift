import SwiftUI

enum SettingsPreferencesGroup {
  case theme
  case cards
  case streamLanguage
  case recommendations
  case watching
  case alerts
}

/// One focused group of global preferences, selected by the Settings category
/// rail. The underlying values and controls remain shared across categories.
struct SettingsPreferencesSection: View {
  let group: SettingsPreferencesGroup
  var onClearWatchHistory: () -> Void = {}
  var onResetNotInterested: () -> Void = {}

  @Environment(AppEnvironment.self) private var environment
  private var themeManager: ThemeManager { environment.themeManager }
  private var auth: TwitchAuthSession { environment.auth }
  private var follows: FollowedChannelsService { environment.follows }
  private var goLiveSettings: GoLiveNotificationSettings { environment.goLiveSettings }
  private var recommendationFeedback: RecommendationFeedbackService { environment.feedback }

  @State private var showClearHistoryConfirm = false
  @State private var showResetNotInterestedConfirm = false
  @State private var showGoLiveOptions = false
  @FocusState private var focusedControl: PreferenceFocus?

  private enum PreferenceFocus: Hashable {
    case theme(AppTheme)
    case cardSize(StreamCardSize)
    case cardStyle(CardPresentation)
    case language
    case recommendations(Bool)
    case chat(Bool)
    case previewAudio(Bool)
    case streamSource(Bool)
    case alerts(GoLiveNotificationSettings.Mode)
    case solidBackgrounds(Bool)
  }

  @AppStorage(StreamCardSize.storageKey) private var streamCardSizeRaw = StreamCardSize.fallback.rawValue
  @AppStorage(CardPresentation.storageKey) private var cardPresentationRaw = CardPresentation.fallback.rawValue
  @AppStorage(PersistenceKey.showChatByDefault) private var showChatByDefault = true
  @AppStorage(PersistenceKey.previewAudio) private var previewAudio = true
  @AppStorage(RecommendationPreferences.enabledDefaultsKey) private var personalizedRecommendationsEnabled = true
  @AppStorage(StreamLanguagePreference.storageKey) private var streamLanguage = StreamLanguagePreference.deviceDefault()
  @AppStorage(PersistenceKey.preferYouTubeSource) private var preferYouTubeSource = true
  @AppStorage(PersistenceKey.disableLiquidGlass) private var disableLiquidGlass = false

  @Environment(\.glassDisabled) private var glassDisabled
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    VStack(spacing: 0) {
      preferenceRows
    }
    .padding(.horizontal, 28)
    .settingsGlassPanel(disabled: glassDisabled)
  }

  @ViewBuilder
  private var preferenceRows: some View {
    switch group {
    case .theme:
      appearanceRow
        .padding(.vertical, 24)
      groupDivider
      reduceTransparencyRow
        .padding(.vertical, 24)
    case .cards:
      streamCardRow
        .padding(.vertical, 24)
      groupDivider
      cardPresentationRow
        .padding(.vertical, 24)
    case .streamLanguage:
      languageRow
        .padding(.vertical, 24)
    case .recommendations:
      recommendationsRow
        .padding(.vertical, 24)
    case .watching:
      previewAudioRow
        .padding(.vertical, 24)
      groupDivider
      chatRow
        .padding(.vertical, 24)
      groupDivider
      preferYouTubeSourceRow
        .padding(.vertical, 24)
    case .alerts:
      goLiveAlertsRow
        .padding(.vertical, 24)
    }
  }

  private var groupDivider: some View {
    Divider()
      .overlay(Color.primary.opacity(0.12))
  }

  private var appearanceRow: some View {
    SettingRow(
      title: "Color Theme",
      subtitle: nil
    ) {
      ForEach(AppTheme.allCases) { theme in
        Button {
          themeManager.theme = theme
        } label: {
          SettingPill(title: theme.displayName, isSelected: themeManager.theme == theme)
        }
        .settingPillStyle(isSelected: themeManager.theme == theme)
        .focused($focusedControl, equals: .theme(theme))
      }
    }
  }

  private var streamCardRow: some View {
    SettingRow(
      title: "Size",
      subtitle: nil
    ) {
      ForEach(StreamCardSize.allCases) { size in
        Button {
          streamCardSizeRaw = size.rawValue
        } label: {
          SettingPill(
            title: size.title,
            subtitle: size.subtitle,
            isSelected: StreamCardSize.resolve(streamCardSizeRaw) == size
          )
        }
        .settingPillStyle(isSelected: StreamCardSize.resolve(streamCardSizeRaw) == size)
        .focused($focusedControl, equals: .cardSize(size))
      }
    }
  }

  private var cardPresentationRow: some View {
    SettingRow(
      title: "Style",
      subtitle: nil
    ) {
      ForEach(CardPresentation.allCases) { presentation in
        Button {
          cardPresentationRaw = presentation.rawValue
        } label: {
          SettingPill(
            title: presentation.title,
            subtitle: presentation.subtitle,
            isSelected: CardPresentation.resolve(cardPresentationRaw) == presentation
          )
        }
        .settingPillStyle(
          isSelected: CardPresentation.resolve(cardPresentationRaw) == presentation
        )
        .focused($focusedControl, equals: .cardStyle(presentation))
      }
    }
  }

  private var chatRow: some View {
    SettingRow(
      title: "Chat",
      subtitle: nil
    ) {
      ForEach([true, false], id: \.self) { on in
        Button {
          showChatByDefault = on
        } label: {
          SettingPill(title: on ? "On" : "Off", isSelected: showChatByDefault == on)
        }
        .settingPillStyle(isSelected: showChatByDefault == on)
        .focused($focusedControl, equals: .chat(on))
      }
    }
  }

  private var languageRow: some View {
    SettingRow(
      title: "Language",
      subtitle: nil
    ) {
      Menu {
        Picker("Stream Language", selection: $streamLanguage) {
          ForEach(StreamLanguagePreference.options, id: \.value) { option in
            Text(option.name).tag(option.value)
          }
        }
        .pickerStyle(.inline)
      } label: {
        SettingPill(title: StreamLanguagePreference.displayName(streamLanguage), isSelected: false, showsMenuIndicator: true)
      }
      .settingsProminentActionButtonStyle()
      .focused($focusedControl, equals: .language)
    }
  }

  private var recommendationsRow: some View {
    SettingRow(
      title: "Personalization",
      subtitle: nil
    ) {
      ForEach([true, false], id: \.self) { on in
        Button {
          personalizedRecommendationsEnabled = on
        } label: {
          SettingPill(title: on ? "On" : "Off", isSelected: personalizedRecommendationsEnabled == on)
        }
        .settingPillStyle(isSelected: personalizedRecommendationsEnabled == on)
        .focused($focusedControl, equals: .recommendations(on))
      }

      Button {
        showClearHistoryConfirm = true
      } label: {
        SettingPill(title: "Clear History", isSelected: false)
      }
      .settingPillStyle(isSelected: false)

      if recommendationFeedback.hasFeedback {
        Button {
          showResetNotInterestedConfirm = true
        } label: {
          SettingPill(title: "Reset Not Interested", isSelected: false)
        }
        .settingPillStyle(isSelected: false)
      }
    }
    .confirmationDialog(
      "Clear watch history?",
      isPresented: $showClearHistoryConfirm,
      titleVisibility: .visible
    ) {
      Button("Clear History", role: .destructive) {
        onClearWatchHistory()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This permanently removes the watch history stored on this device.")
    }
    .confirmationDialog(
      "Reset “Not Interested”?",
      isPresented: $showResetNotInterestedConfirm,
      titleVisibility: .visible
    ) {
      Button("Reset", role: .destructive) {
        onResetNotInterested()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Channels you marked “Not interested” can be recommended again.")
    }
  }

  private var goLiveAlertsRow: some View {
    SettingRow(
      title: "Alerts",
      subtitle: String(localized: "Off until you opt in. All Channels includes future follows; choosing individual channels keeps new follows off. These alerts appear only inside Strozz.")
    ) {
      Button {
        goLiveSettings.disableAll()
      } label: {
        SettingPill(title: String(localized: "Off"), isSelected: goLiveSettings.mode == .off)
      }
      .settingPillStyle(isSelected: goLiveSettings.mode == .off)
      .focused($focusedControl, equals: .alerts(.off))

      Button {
        goLiveSettings.enableAll()
      } label: {
        SettingPill(title: String(localized: "All Channels"), isSelected: goLiveSettings.mode == .all)
      }
      .settingPillStyle(isSelected: goLiveSettings.mode == .all)
      .focused($focusedControl, equals: .alerts(.all))

      NavigationLink {
        GoLiveAlertsSettingsView(follows: follows, settings: goLiveSettings, auth: auth)
      } label: {
        SettingPill(title: String(localized: "Choose Channels"), isSelected: goLiveSettings.mode == .selected)
      }
      .settingPillStyle(isSelected: goLiveSettings.mode == .selected)
      .focused($focusedControl, equals: .alerts(.selected))

      Button {
        showGoLiveOptions = true
      } label: {
        SettingPill(title: String(localized: "Review Options"), isSelected: false)
      }
      .settingPillStyle(isSelected: false)
    }
    .fullScreenCover(isPresented: $showGoLiveOptions) {
      GoLiveAlertsSetupView(follows: follows, settings: goLiveSettings, auth: auth)
    }
  }

  private var previewAudioRow: some View {
    SettingRow(title: "Preview Audio", subtitle: nil) {
      ForEach([true, false], id: \.self) { on in
        Button {
          previewAudio = on
        } label: {
          SettingPill(title: on ? "On" : "Off", isSelected: previewAudio == on)
        }
        .settingPillStyle(isSelected: previewAudio == on)
        .focused($focusedControl, equals: .previewAudio(on))
      }
    }
  }

  /// When a creator is simulcasting live on YouTube, default playback to the
  /// YouTube source (generally lower latency than the proxied Twitch path).
  /// Off leaves Twitch as the default; either way the in-player Stream Source
  /// picker still lets the viewer switch per stream.
  private var preferYouTubeSourceRow: some View {
    SettingRow(
      title: "Stream Source",
      subtitle: "Prefer YouTube when a simulcast is available."
    ) {
      ForEach([true, false], id: \.self) { on in
        Button {
          preferYouTubeSource = on
        } label: {
          SettingPill(title: on ? "On" : "Off", isSelected: preferYouTubeSource == on)
        }
        .settingPillStyle(isSelected: preferYouTubeSource == on)
        .focused($focusedControl, equals: .streamSource(on))
      }
    }
  }

  /// Reduce Transparency toggle: swaps translucent Liquid Glass surfaces for
  /// opaque, high-contrast fills app-wide. The OS "Reduce Transparency"
  /// accessibility setting forces this on regardless of the in-app choice.
  private var reduceTransparencyRow: some View {
    SettingRow(
      title: "Solid Backgrounds",
      subtitle: reduceTransparency
        ? "Required by the system Reduce Transparency setting."
        : nil
    ) {
      ForEach([true, false], id: \.self) { on in
        Button {
          disableLiquidGlass = on
        } label: {
          SettingPill(title: on ? "On" : "Off", isSelected: disableLiquidGlass == on)
        }
        .settingPillStyle(isSelected: disableLiquidGlass == on)
        .disabled(reduceTransparency)
        .opacity(reduceTransparency ? 0.4 : 1)
        .focused($focusedControl, equals: .solidBackgrounds(on))
      }
    }
  }

}
