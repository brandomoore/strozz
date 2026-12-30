<p align="center">
  <img src="Branding/strozz_logo.svg" alt="Strozz logo" width="128" />
</p>

<h1 align="center">Strozz</h1>

<p align="center">
  Your streams, together on Apple TV — Twitch, YouTube, and Kick simulcasts, with chat and native emotes.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <a href="https://www.apple.com/apple-tv-4k/"><img src="https://img.shields.io/badge/Platform-tvOS-black.svg?logo=apple" alt="Platform: tvOS" /></a>
  <a href="https://github.com/sponsors/thatcube"><img src="https://img.shields.io/badge/Donate-%E2%9D%A4-db61a2?logo=githubsponsors&logoColor=white" alt="Donate" /></a>
</p>

**[Download Strozz on TestFlight](https://testflight.apple.com/join/36mzCevV)** —
free public beta for **Apple TV, iPhone, and iPad**.
**[Website](https://strozz.brando.page)** · **[Installation help](#getting-started)**

Strozz brings live streams and chat together on the big screen. Watch Twitch and
YouTube, follow supported creators across their YouTube and Kick simulcasts, or
watch several channels in multi-view. It's built for the Apple TV remote and the
tvOS focus engine — not a stretched phone app — with native 7TV, BTTV, and FFZ
emotes. It's free and open source.

An **iPhone and iPad app (iOS 18+)** is part of the same TestFlight beta.
It shares the Twitch streaming, account, and chat services,
with a separate touch interface rather than the TV's remote controls.

## Features

The feature list below describes the Apple TV app. See
[iPhone and iPad](#iphone-and-ipad) for the smaller mobile feature set.

### Watch

- **Chat beside the video.** Live streams play with the video on the left and a
  chat pane on the right, so you never have to choose between watching and
  reading along.
- **Low latency by default.** A low-latency mode closes most of the gap to the
  live edge, so you're not minutes behind the moment. Healthy playback that
  drifts behind uses a held 1.05x catch-up rate, without an automatic seek/reload
  or repeated speed changes as the segment buffer fluctuates.
- **Rewind live.** Seek back within the live window (DVR) to catch what you
  missed without leaving the stream.
- **Pick your quality.** Choose Auto or an explicit resolution, ordered
  highest-to-lowest, and Strozz remembers your choice.
- **Audio-only mode.** Drop to audio with a reactive visualizer — handy for
  music streams, Just Chatting, or background listening.
- **Sleep timer.** Set a timer or "end of stream," with a gentle "still
  watching?" check, a starry sleeping screen, and one press to snap back to the
  live edge.
- **VODs and clips.** Watch past broadcasts and top clips from channel pages;
  VODs support variable speed (0.5×–2×), with synced chat replay for Twitch.
- **Multi-view.** Watch several live channels at once, picked from your follows
  and recommendations.
- **Live captions (beta).** Optional on-device captions for streams, with size,
  position, and styling controls.

### Chat

- **Third-party emotes, built in.** 7TV, BTTV, and FFZ emotes (global and
  channel, including animated ones) render right alongside Twitch's native, sub,
  and channel emotes.
- **Badges and bits.** Global and channel badges plus cheermotes are shown just
  like they are on the web.
- **Read anonymously, or chat when signed in.** Chat connects anonymously by
  default and auto-reconnects; sign in to send messages. On joining, chat
  includes up to 20 messages from the past hour per Twitch or Kick channel
  when available. Twitch history comes from Recent Messages; Kick supplies
  its own. Live chat starts independently. On Apple TV, pausing on a live
  preview or multiview pane for a second can preload the latest messages.
- **Replay keeps up with live recordings.** After a deep rewind, chat replay
  checks for newly archived comments rather than stopping at the current last page.
- **Make chat yours.** Adjust text and emote size, font (including
  OpenDyslexic), spacing, width, and layout — side, overlay, or glass.
- **Live moments surfaced.** Polls, predictions, hype trains, creator goals, and
  incoming/outgoing raids appear as calm, display-only overlays.
- **Simulcast chat merge (experimental).** When a streamer you're watching is
  also on YouTube or Kick, their linked chats share one pane and live viewer
  counts stay visible independently of the selected video platform. Switching
  between that creator's video sources does not clear or reconnect their chats.
  Twitch and Kick use push delivery; YouTube uses polling without an additional
  per-message delay after each received batch.

### Discover

- **Choose your platforms.** On first launch, choose Twitch, Kick, or both on
  Apple TV, iPhone, and iPad. Change this later in **Settings > Platforms**
  (TV) or **Account > Platforms** (mobile). Disabled platforms are hidden from
  browsing, recommendations, account prompts, video sources, and merged chat.
  At least one stays enabled. The choice is local to each device; saved accounts,
  creator links, and watch history are kept. Existing YouTube features are unchanged.
- **Home built around your follows.** See the channels you follow that are live
  now, plus recommendations.
  Twitch broadcasts marked as DRM-encrypted are hidden from live discovery because
  Strozz cannot play them. Channels return when their broadcasts are unencrypted;
  your follows are never changed.
  Press and hold a stream card, then choose **Go to [game name]** to browse
  that category across your enabled platforms. Available for Twitch and Kick on
  Apple TV, iPhone, and iPad when the card has a category.
- **Streaming together.** Live Twitch channel pages on Apple TV, iPhone, and
  iPad list confirmed Stream Together participants, such as "Burn + willneff."
  Names refresh while the page is active; channel identity, follows, and playback
  still belong to the channel you opened.
- **Stable loading rows.** Home and Browse use card-sized placeholders while
  loading. Home fetches live feeds in parallel and shows the first rows together.
  Existing cards stay visible during refresh, and Home's
  horizontal rails keep their space even when a result is empty.
- **Recommendations you control.** Discover live creators related to your
  regulars and follows, including people playing different games. Strozz also
  matches recurring stream topics and categories. Live viewing starts counting
  after two minutes of playback. Watching several channels at one event on the
  same day counts as one day of interest, not a lasting preference. Viewing
  days and title keywords stay on this device. You can clear history or turn
  personalization off in Settings.
- **Browse and search.** Browse Twitch and Kick streams together or choose
  **All**, **Twitch**, or **Kick**. Explore categories and search channels.
- **Channel pages.** Top clips, past broadcasts, and similar channels for every
  channel.
- **Top Shelf.** Your live follows and recommendations surface on the tvOS home
  screen above the app icon.
- **YouTube, too.** Watch supported creators' public YouTube live streams and
  simulcasts without a YouTube account. YouTube sign-in and subscription import
  are not supported; existing local YouTube credentials and imported subscriptions
  are removed when the app starts. Saved creator links and watch history are kept.

### Make it comfortable

- **Themes.** System, Dark, OLED, and Light.
- **Night Shift.** An optional warm screen wash that eases in after sunset on a
  solar or manual schedule.
- **Tune the grid.** Adjustable stream-card sizes and a stream-language filter.

## Kick playback (in development)

Kick is part of the existing **Browse**, **Following**, recommendations, search, and Apple TV
multiview lineup, not a separate tab. Search channel names or category keywords;
exact Kick channel names and `kick.com` channel URLs also work, including
Kick-exclusive creators. Search results open channel profiles, including offline
channels, rather than attempting to play an offline stream.
Playback does not require a Twitch or Kick account.

**Browse** opens a live-stream grid on Apple TV, iPhone, and iPad. **All** mixes
Twitch and Kick; the platform filter also applies to **Categories** and mobile
Browse search. The stream-language preference applies to both directories.
**Load more** appends the next Kick page without moving existing cards. Twitch's
anonymous directory supplies one ranked page rather than cursor pagination.
Home, Browse, and Search show matching Twitch and Kick games as one category.
Open it to see streams from both platforms, or use Browse's platform filter to
see just one. Separate editions stay separate. Directory access needs no
extra sign-in, but uses Kick's undocumented website API and can be affected by
provider changes. One platform's failure leaves the other available with an error.

To bring in your real Kick follows, open **Account > Connect Kick** in Strozz on
iPhone or iPad. Sign in on the Kick website shown inside the app; the complete
follow list then syncs through private iCloud records to Strozz on devices using
the same Apple Account. Apple TV's **Settings > Accounts > Kick** includes a code
that opens this setup in the installed mobile app. Website cookies stay in that
mobile device's separate WebKit profile; they are not sent to Apple TV or a Strozz
server. Connecting another mobile device uses its own website session.

Follow membership refreshes while the connected mobile app is open. Open it after
following or unfollowing someone on Kick; Apple TV can refresh stream availability
independently. **Sync Kick follows** retries an import, and **Disconnect Kick from
Strozz** removes the shared connection without unfollowing anyone on Kick.
Failed or incomplete imports preserve the previous list and show an error.
This integration uses Kick's undocumented website follow endpoint, not an
official OAuth follow scope; provider changes or access restrictions can require
reconnecting or an app update.

Confirmed Twitch/Kick creator links are merged into one card, with combined
viewer counts when both streams are live. Cards show the reported live audience
before playback. Home's **Top streams** ranks merged cards by the same combined
viewer count shown on each card. Confirmed YouTube viewers can change the order
as counts arrive, without delaying the initial list. On Apple TV, the order
stays steady while the row has focus. An unavailable count is not
shown as zero. Top streams can discover links from public Twitch profiles,
matching YouTube accounts published on both Twitch and Kick, and live YouTube
broadcasts that link back to the creator. Matching usernames alone never merge
accounts. Missing or conflicting evidence can leave streams separate.

Personalized recommendations include live Kick candidates
from matching categories, using followed categories and device-local watch
history. History and feedback use provider-qualified identities; an unrelated
same-named account cannot inherit another platform's history or rejection.
Confirmed creators rejected with **Not interested** stay excluded across their
linked accounts. Individual channel/category metadata requests go to the relevant
platform; the stored history and watch counts are not uploaded.
In **All**, Browse and search merge confirmed
co-streaming creators into one card with both platforms and combined viewer
counts, including when the second source arrives on a later page. Unrelated
accounts with matching names stay separate. The single-platform filters show
only that platform's streams.

Kick channel profiles show identity, biography, live status, public clips with
pagination, available past broadcasts, and related live channels. Clips use the
native video player. Recorded broadcasts use the shared
TV transport controls and the native mobile recorded-video player; mobile resume
positions preserve the Kick broadcast identity. Playback resolves a fresh media
URL rather than storing a temporary stream URL. Private, deleted, pruned, and
still-live recordings are not offered as past broadcasts. Kick archive chat replay
is not currently available in Strozz.
Mobile archive verification has an unresolved video freeze in iOS 26.2 Simulator,
also reproduced with a standalone Apple player. Physical-device Kick archive
playback remains unverified; working clips and live streams do not establish it.

Apple TV Top Shelf preserves each channel's provider, including deep links and
independent live-status refreshes. Confirmed co-streamers stay one shelf item,
including when a source goes offline. A Kick channel is never sent to Twitch's
stream endpoint, and a Twitch connection failure does not block public Kick refreshes.

While watching Twitch, choose **Kick** in the TV player's stream-source menu, or
enter the Kick channel under **Quality > Stream source** on mobile. Verify the
destination handle: handles can differ across platforms. Source switching happens
inside the existing player without returning to browsing or opening another
player. Switching resolves fresh playback and can briefly buffer; it is not a
gapless video transition.

Kick video uses Strozz's native incremental low-latency engine, with Auto and
explicit advertised qualities. Kick uses the same TV player controls, chat
layout/settings, quality menu, and rewind interface as Twitch. On mobile it uses
the same player, chat layout, playback settings, mini-player, and background PiP
lifecycle. Only provider capabilities differ: Kick chat is read-only, and Twitch
watch rewards and past-broadcast handoff require Twitch video. If the creator has
a linked Twitch account, sending still goes to that Twitch channel while watching
Kick or YouTube. A Kick-only creator is never treated as a same-named Twitch
account. Kick chat sending is not included. Automatic playback diagnostics remain
enabled through the shared players.
Access restrictions and unavailable streams are shown explicitly; Strozz does
not bypass provider access controls. These changes are not yet in the published
TestFlight build.

Use **Linked creator channels** in TV chat settings or mobile playback/chat
settings to add or correct this creator's Twitch, Kick, and YouTube accounts.
Links are saved on this device and restored when opening a linked account.
Home checks visible live cards without waiting for you to open a stream.
A YouTube badge can appear even when YouTube doesn't report a viewer count.
Automatic discovery checks a shared catalog that prioritizes popular streams
and falls back to public profile links and verified live YouTube broadcasts,
not an assumption that matching handles identify the same person. Keep the
primary account and currently playing account linked; switch video before
removing a playing peer. Unknown or ambiguous accounts need an explicit link.

## Getting started

Get Strozz through **[TestFlight](https://testflight.apple.com/join/36mzCevV)**,
Apple's app for trying betas. The public beta is available now for iPhone, iPad,
and Apple TV. Install TestFlight, open the invitation, and tap **Accept**, then
**Install**.

For **Apple TV**, accept the invitation in TestFlight on an iPhone or iPad first.
Then open TestFlight on your Apple TV using the same App Store account and
install Strozz.

You'll need **tvOS 18+** or **iOS/iPadOS 18+**. A Twitch account is optional for
browsing and reading chat. Developers who want to build or contribute can use
**[CONTRIBUTING.md](CONTRIBUTING.md)**.

## Reporting bugs & requesting features

Found a bug or have an idea? Please open a
[GitHub issue](https://github.com/brandomoore/strozz/issues). Including your Apple TV
model, tvOS version, and the stream where something went wrong helps a lot. See
**[CONTRIBUTING.md](CONTRIBUTING.md)** for details.

## Website

The landing page lives in `website/` and uses Cloudflare Workers Static Assets.
It has one small local interaction script, with no JavaScript libraries,
third-party fonts, or analytics.
The build copies the canonical logo from `Branding/`; do not maintain a separate
website logo.
The public invite and availability live in `website/beta.json`. Keep availability
set to `review` until App Store Connect confirms external testing is available
for both iOS and tvOS builds in the public group; then set it to `available`,
update the getting-started notice above, rebuild, and deploy. The build generates
the download labels from this state so an unapproved beta never claims to be ready.
The hero and header download actions open the same TestFlight invitation directly.
The app's public privacy policy is served at `/privacy/`.
The hero uses three CSS motion paths around a TV. Nearby emotes gently dodge the
mouse (up to 24px away plus a small sideways wiggle and tilt, with a 320ms
transition) and spring back when it leaves. Landing on visible artwork holds
its current pose and orbit for 500ms to give you time to click, with a cooldown
before it can rest again. Moving off it releases the hold; touch scrolling is
unaffected. The local
`orbits.js` script only runs its frame loop while the mouse is interacting and
resets on pause, scrolling, focus/visibility changes, or reduced motion.
Clicking the TV toggles a native pause checkbox; keyboard users can Tab to it
and press Space. CSS motion and this control still work without JavaScript.
Reduced motion disables both orbiting and cursor nudges.
Clicking the visible artwork replaces an emote with six randomly selected,
unused reactions that disperse onto all three orbits and stay there. Related
reactions are preferred; other families fill the burst when those are already
on screen. These offspring are clickable too. The 203-reaction catalog in
`website/emote-catalog.json` groups happy, laughing, nervous, sad, and party
emotes; the builder embeds inert JSON and generates `/credits/` from that same
source. Image pixels/decodes are shared and loaded only when needed.
No artwork appears twice at once, including during fade-outs. Pending catches
reserve their choices before loading images so overlapping clicks stay unique.
Failed or obsolete batches release those reservations. If too many catches
are loading at once, the parent remains in orbit and a short status message asks you
to try again when the choices are free.
At 120 active emotes, new catches fade out the oldest (except the focused
keyboard control). At most six retiring nodes remain during their short fades.
The population is local to the page and resets on reload.
Transparent pixels and `object-fit` padding do not count as hits, even during
arrival animations. Offspring have slightly larger 28–38px artwork, gentler
repulsion, and a settling interval.
Native keyboard focus transfers to a new emote when its parent is consumed.
Paused or reduced-motion growth happens without travel/fade animations;
lifecycle changes settle the population rather than deleting it.
Failed offspring loads preserve the parent and show a retry message. Failed
initial image/pixel reads leave that artwork decorative and log a warning;
there is no rectangular hit-box fallback.
FFZ artwork uses published API image URLs alongside the self-hosted Party Parrot SVG.
Use static image renditions so pausing stops all artwork movement. FFZ images
load anonymously without a referrer; CSP allows only that CDN in addition to
local images. Keep this provider disclosure in `/privacy/` and the source
listings and Party Parrot license in `/credits/` accurate when changing artwork.
The build replaces its generated emote directory so removed artwork is not
accidentally redeployed.

With Node.js and an authenticated Wrangler CLI:

```sh
node --test tools/*website*.test.mjs
node tools/build-website.mjs
wrangler deploy --config website/wrangler.jsonc
```

The configuration owns only `strozz.brando.page`. The domain and HTTPS certificate
are managed by Cloudflare. App builds and website deployments are independent;
changing the website does not require building or installing the apps.

## iPhone and iPad

The mobile version includes personalized Twitch recommendations, a full followed
channel directory, channel profiles, past broadcasts with local resume, category
browsing, search, native low-latency live playback with Auto
and fixed qualities (including audio-only), and live chat with Twitch/7TV/BTTV/FFZ
emotes. Sign in through **Account > Sign in to Twitch**, open the Twitch link,
approve the displayed code, then return to Strozz. Browsing, playback, and
reading chat also work anonymously.

On iPad, a collapsible native sidebar keeps **Home**, **Browse**, **Account**,
and live followed channels available while browsing. Tap a live channel to open
the full-width player; the sidebar stays out of playback. Home and the sidebar
share one followed-channel list, so no extra follow fetch is needed. Narrow iPad
windows and iPhone retain compact tab navigation.
The iPad sidebar uses compact rounded navigation rows and three-line channel
summaries with inline viewer counts. Home's feed tabs share the native toolbar
instead of stacking duplicate headings above the streams.

Tap a chat emote on iPhone or iPad to open a larger preview with its name and,
when recognized, its provider. Supported providers use higher-resolution artwork;
if that image is unavailable, the sheet labels its fallback to the chat image
and offers retry when loading fails. Animated previews respect both the chat
animation preference and Reduce Motion.
Dismiss the sheet to return to chat without stopping playback.

The smile button in the mobile chat bar opens a native emote browser. Search
the current channel's and global emotes, or filter by Twitch, 7TV, BetterTTV,
or FrankerFaceZ using the one-tap **All / Twitch / 7TV / BTTV / FFZ** row.
Switching providers keeps the current search. Tapping an emote inserts its exact
code at the draft's cursor (or replaces selected text), with spacing, without
sending the message.
Touch and hold for **Copy emote name** or a larger preview. The existing
inline-emote preview also offers Copy. Anonymous viewers can browse and copy
without signing in. Emote thumbnails load as they become visible and honor
the animation preference, Reduce Motion, and background suspension.
This browses the chat's enabled catalog, not every emote on each provider's
website; Twitch subscriber emotes still require the appropriate access to send.

Native Twitch GIPHY messages display as compact GIF previews on Apple TV and
iPhone/iPad; tap a mobile preview to enlarge it. Strozz reads Twitch's `gifs`
attachment tag rather than expanding arbitrary pasted links. Previews use the
small GIPHY rendition without the original tracking query, load when visible,
and pause offscreen or in the background. Animated-emote settings and Reduce
Motion also apply to GIFs. Preview dimensions stay fixed while loading, and
unavailable images retain a readable label. This supports receiving GIFs, not
a GIF picker or sending them; Kick's existing animated emotes remain unchanged.

The rounded chat composer grows as you type. Its **…** button opens **Chat
settings** when the draft is empty and becomes **Send** when there is text.
The keyboard's Send key also sends; pasted multiline text remains supported.
The composer follows the selected theme and uses an opaque surface with Reduce
Transparency. At the default system text size, the input is 44 points tall and
the bottom bar is 52 points tall, excluding the device safe area. Send/settings
keeps a 44-point touch target around its smaller visible circle, concentric with
the rounded trailing corner and inset by 4 points. Multiline drafts
and larger accessibility text can increase the height; resizing chat or changing
chat message size does not scale the composer.

Opening a mobile stream shows its profile photo, description, category, and
playback controls. After four seconds of inactivity they collapse together,
leaving video and chat; tap the video to show or hide them again. Pausing,
loading, VoiceOver, and open playback-control sheets keep them visible. The
video surface and chat session stay mounted throughout the transition.
Chat starts directly below the collapsed profile without a permanent heading;
a connection status appears only while chat is reconnecting.
Messages fade gently over the top 48 points of the chat viewport, without
changing scroll insets or fading the composer. Reduce Transparency and Increase
Contrast disable that fade.
The floating Jump to present button uses native Liquid Glass on iOS 26 or later,
with a standard bordered fallback on older systems or with Reduce Transparency.
Player buttons use native interactive Liquid Glass, with adjacent top-right and
bottom-right actions sharing one continuous glass capsule per group, not separate
circles. Audio-mode actions use the same grouping. Each action retains its own
44-point touch target. On iOS 26 or later, glass containers render the groups
together. Over video, clear glass and light icons stay consistent across app
themes, including in the mini-player. Reduce Transparency uses opaque
surfaces, and older systems use regular material. This includes mini-player and
audio/chat-mode controls; controls elsewhere in the app retain their existing style.

The video controls show one horizontal readout row: a viewer icon and compact
count, then a red live dot with elapsed time, without chips or backplates. Each
icon stays close to its value, with more space between the two groups. The red
dot appears only at the live edge. The readouts
hide with the controls; the Account > Overlays duration preference still applies.
The actionable Back to live control uses the same glass treatment as the buttons.
Playback quality
remains in the quality menu rather than repeating below the profile. Channel
points appear as a compact balance and the channel's own 18-point currency icon
beside the message box, eight points from the leading edge (a gift icon is used
when no image is available). Tap it for the streamer's currency name, exact
balance, watch streak, and any rewards errors; opening it does not spend points.
Only a loaded balance is shown, never a guessed zero.

Fullscreen/rotation uses diagonal expand/contract arrows. Chat visibility uses
the messages/messages-off glyphs. The chat toggle appears only
in landscape: iPhone starts video-only and can open or hide side-by-side chat;
iPad offers the same toggle when its side-by-side layout is available. Portrait
chat stays below the video without a misleading sideways collapse button.
Fullscreen video hides the system status bar; leaving fullscreen or minimizing
restores the normal system appearance. On iPhone, fullscreen video fills the
landscape height through the bottom safe area; controls retain their safe inset.
The scrim covers the entire video; only fullscreen controls receive extra bottom
clearance, not portrait or side-chat controls.
Opening the portrait chat keyboard keeps the video full-width at 16:9 and reduces
the space available to chat instead.
Pinch an expanded live video to zoom continuously from 1x to 4x, then drag to pan
within the picture. Controls and chat do not scale. Pinch back to 1x to reset;
minimizing, backgrounding, switching playback modes, or changing the video layout
also resets the zoom. Native PiP remains uncropped, and the in-app mini-player
keeps its existing move/resize gestures rather than content zoom.
The mini-player's shadow follows the same animated surface as the video, without
a separately animated background panel.
By default, side chat uses at most one third of the available width, capped at 320 points.
Drag the divider beside the video, or use **Chat settings > Side chat > Width**,
to make it narrower or wider. The saved width is local to the mobile app and
adapts to smaller windows, never taking more than half the available width or
crowding the video's controls.
**Automatic width** restores the original sizing. The divider also supports
VoiceOver adjustment; it is absent in portrait, fullscreen, and the mini-player.
The resize handle hides and reappears with the playback controls. Dragging keeps
the controls visible and restarts their idle timeout when you release it.
**Playback mode** offers **Video and chat**, **Audio and chat**, and **Chat only**.
Audio and chat uses the stream's audio-only rendition and keeps playing in the
background without PiP. Chat only stops media playback and downloads while
leaving chat connected. Both give chat the full window, with a compact toolbar
for changing modes or closing the stream; audio mode also has pause and mute.
Returning to video restores the last video quality at the live edge. A missing
audio-only rendition is reported rather than silently downloading hidden video.
The aspect-fitted video is centered vertically and horizontally in the left pane.
Landscape profile details appear with the controls over the lower video area,
so revealing them does not move or resize the video. One mounted chat view moves
between portrait and landscape instead of rebuilding the timeline and composer.
Each stream's player view retains its own model and video controller until that
view is removed, so replacing a minimized stream cannot detach the incoming video.
Drafts, in-flight sends, and the chat reading state are shared across those layouts.
Tapping the video or rotating dismisses the keyboard without discarding a draft.
The composer shows an upward arrow to send, or the settings dots when empty.
Chat keeps its exact-height scrollback, but only emotes intersecting the viewport
animate. Offscreen animation buffers are released, and all chat animation pauses
during minimization, while chat is hidden, or in the background. Incoming chat
continues to collect in its bounded buffer; hidden/gesture-time view updates are
deferred until chat is visible again, without reconnecting or changing playback.
Unchanged mobile message rows retain their rendered content as messages arrive.
Chat badges, emotes, and GIFs use native image views backed by the same SDWebImage
cache, avoiding per-image Combine publisher overhead during long sessions and
resizing. Animation remains controlled by the viewport and accessibility settings.
On both platforms, static WebP emotes also render with animations enabled.
Animated and first-frame images use separate shared cache entries so turning
animations back on cannot reuse a frozen preview.
Development builds keep a bounded, local `Library/Caches/MobilePlaybackDiagnostics`
record of player state, fresh decoded-frame age, PiP state, and video-layer
attachment/visibility. Sampling is limited to once every two seconds and uses
the existing background telemetry writer; it does not store stream URLs, chat
messages, or credentials. This allows a blank-video recurrence to be inspected
without attaching a debugger. Release builds do not collect these snapshots.

Chat settings are also available from **Account** and when reading anonymously.
Adjust mobile size presets, fonts, spacing, emote sizing and animation, badges,
mention/reply/keyword highlights, and extra-delay chat sync. Existing mobile
sizes remain the defaults; resetting appearance preserves saved keywords.
Incoming YouTube and Kick chat use this creator's linked accounts, with separate
feed toggles. New preferences enable both; existing saved choices are respected.
While watching, use **Linked creator channels** to edit and save the creator's
accounts. Feed toggles do not disable live viewer statistics. Sending remains
Twitch-only, targeting the linked Twitch account rather than the selected video.

Twitch live video uses the native engine for both Auto and fixed resolutions on
TV and mobile. The older Auto Low Latency/High Quality choices are removed, and
saved legacy selections migrate to Native. Unsupported media or exhausted native
retries show a clear failure and **Try Again**, never an automatic standard-player
fallback. Audio Only, VOD, alternate video sources, and explicitly requested
AirPlay receiver playback retain their separate transports.

Home automatically previews one mostly visible stream at a time, nearest the
middle of the screen. A small, leading-aligned heading scrolls with the feed
instead of occupying a fixed navigation bar. Previews are always muted and stop when you scroll away,
switch tabs, open a stream, or background the app. Lower-bandwidth preview
renditions are preferred; an undecodable preview gets one Source-quality retry.
Live Twitch previews on both platforms use the native low-latency engine and
its guarded recovery path, rather than a separate standard-HLS player.
Home defaults to **For you**: live followed and most-watched channels lead the
feed, followed by personalized discovery from the shared recommendation engine.
Watch frequency on this device ranks familiar channels; global popular streams
are only the signed-out/no-history or personalization-disabled feed.
**Following** is a flat list of every followed channel, including offline ones.
Tap an offline channel to open its profile and past broadcasts; long-press any
followed row for its profile or a saved broadcast's Continue option.
**Home, Browse, and Account** remain in the bottom bar. Home also shows up to six
compact live-followed shortcuts. Large stream thumbnails show a red-dot **Live** badge at top-right,
viewer counts at bottom-left, and the muted
preview indicator at bottom-right. Compact Following thumbnails combine a red
live dot and viewer count in one small badge, without a separate LIVE pill.
Anonymous/demo recommendations are
never presented as personal follows.
The category rail scrolls to the screen edges, and the feed draws behind the
floating tab bar while leaving enough end-of-feed clearance to reach the last card.
For you / Following pins below the status bar as you scroll; the Strozz heading and
category filters scroll away.

Home loads nearby live thumbnails ahead of scrolling in either direction and
reuses recent images when you scroll back. Late images fade in. Tap a live
card to expand it into the player. Reduce Motion skips both animations.

Mobile loading placeholders use the same artwork and reserved text-line sizes as
the loaded cards. Live-followed shortcuts remember the last successful live count
per account (up to six) and reserve that many skeleton cards while loading.
An unknown account starts with six placeholders. Loaded results show only live
channels, without unused rows; no live channels produces a compact empty message.
Changes in row count resize smoothly, unless Reduce Motion is enabled. Cached
counts are not changed by category filters or failed requests, and this adds no
requests, polling, or loading animation timers. The section is omitted once the
account is confirmed signed out. Chat wraps long names and links within the pane;
scroll up to read earlier messages, then tap the floating **Jump to present**
button to resume following live chat. It disappears at the live edge without
reserving an empty status row or changing the chat viewport.

Swipe down anywhere over the live video, or tap its down chevron, to shrink it into
Strozz's in-app mini-player and return to the page you opened the stream from.
The video and its control shading follow your pull together; a short pull springs back, and
Reduce Motion skips the resizing animation. The mini-player's pause and close
controls fade away after four seconds of playback. Tap once to reveal hidden
controls, then tap the video again to expand it. Dragging or pinching also reveals
the controls and restarts the timer. Controls stay available while paused,
loading, showing an error, or using VoiceOver. Select another stream or broadcast
to replace playback.
Drag the mini-player with one finger to move it, or pinch to resize it. It keeps
the video's proportions and stays within the available screen area. Its placement
is retained when expanding and minimizing the same stream or returning from native PiP.
Quick drags coast briefly on release; the edges and resize limits have gentle
resistance and settle back smoothly. A deliberate fast upward or downward flick
carries the mini-player to that edge; gentle releases keep a short, bounded glide.
Grab it again to stop the glide.
Reduce Motion keeps movement direct, without momentum or elastic settling.
Player controls use white icons without individual backplates. The expanded
player keeps one even, full-frame dark gradient with gentle extra edge shading.
The mini-player uses one full-width fade over roughly the top half, extending
farther down on smaller cards to keep the transition gradual. It disappears with
the controls. Reduce Transparency strengthens the gradients without replacing
the picture with an opaque panel.
Home previews stay paused while a live stream is playing.

When you leave Strozz, supported video playback switches to native iOS Picture in
Picture. Returning to the app brings playback back to its previous expanded or
mini-player layout; PiP's system restore control returns directly to the expanded
player at the top of the page, without first landing in the mini-player.
Closing native PiP stops playback. If native PiP cannot start, background playback
is suspended and resumes when you return. In-app minimization still works when
native PiP is unavailable, including audio-only playback.

Past broadcasts use native on-demand controls with seeking. **Continue watching**
on Home and channel profiles resumes saved progress; finished broadcasts leave
that list. Watch history and resume positions stay on this device, are separated
by signed-in account, and do not import Twitch's or the Apple TV's watch history.
Account provides a personalization toggle and a confirmed history/progress reset.
Signed-out/demo streams never masquerade as followed channels.

Video sits above chat on a portrait iPhone; landscape iPhone shows video alone.
A wide iPad window places chat beside video, while narrow multitasking windows
stack them. Dedicated over-video controls provide play/pause, mute, quality,
**Back to live** (return from paused/delayed playback), fullscreen/rotation,
chat visibility, sharing the Twitch link, and Apple's AirPlay picker. Rendering
still uses AVKit. Controls hide after inactivity and reappear on tap; they stay
available when paused or using VoiceOver. AirPlay switches native low latency
to standard playback because a receiver cannot access the app's loopback
media server; keep the app open while using it. When running on a Mac, a separate
compact volume pill in the bottom bar has a slider and mute button for Strozz's
audio, without changing system volume. Click the track to jump to a level, or
drag the thumb to adjust it. The level is retained when changing
streams and is also available in audio-only mode. System,
Dark, OLED, and Light appearances are available in Account, and chat follows
Dynamic Type and Reduce Motion. App panels use opaque theme-aware surfaces.
Browse opens the mixed live-stream grid. **Categories** shows three cards across
on iPhone (two at accessibility text sizes) and an adaptive grid on iPad.
Typing in Browse's search field switches to compact
channel and category results with artwork and viewer counts.

TV and mobile share the stream loading view and a loading/ready/unavailable
presentation contract. Until playback is prepared and video is displayable,
mobile shows the channel poster, avatar, and one native loading indicator;
play/pause and other transport controls are not layered over it. Close remains
available, and errors replace loading with a retry action.
The mobile **Live** badge describes the achievable playback edge, not the
broadcast's absolute delivery delay. **Back to live** appears only while paused
or measurably behind; unknown timing shows **Checking live** instead. The status
uses the shared source-relative delay estimate and catch-up tolerances so normal
segment/buffer variation does not flash an unnecessary jump button.
Player stream information on TV and mobile also shows a compact clock-and-duration
readout (for example, **2h 14m**), using Twitch's broadcast start time rather than
the viewer's watch time. **Overlays > Stream Duration** in the TV player controls
can hide it; mobile offers the same option under **Account > Overlays**. It is
enabled by default and saved per device. The readout updates once per minute,
keeps counting while playback is paused, and is omitted when the start time is
unknown. Mobile fetches this optional metadata separately so it cannot delay
playback startup.

This is not full TV feature parity: VOD chat replay, Twitch clips, multiview,
interactive reward redemption/polls, and advanced TV settings are not included.
Public Kick clips are available from Kick channel profiles.
Mobile supports background Picture in Picture and preserves the previous
expanded or in-app mini-player layout on return. A suspended native session
resolves fresh stream URLs instead of reviving an expired engine.
Paused/rewound positions are preserved when still available; an
expired position shows an error rather than silently jumping to live.
Like TV, mobile recreates both its player and AVKit rendering owner on foreground
return and media-service reset, preserving mute, volume, quality, and pause/DVR
intent. Both targets use the same audio-session setup and bounded date-position
restoration. Audio activation failures surface an error without exhausting the
native stream retry budget; interruptions honor the system's resume permission.
Transient native-engine failures get up to two fresh native attempts in a
rolling minute. Unsupported formats or repeated failure stop with an explicit
native error and Retry rather than switching to standard playback.
If audio advances without decodable video, the mobile player makes one recovery
attempt using the primary video rendition and displays the actual selected
quality and a notice. A failed recovery shows an error instead of staying black.

Use the same Twitch client configuration described in CONTRIBUTING.md, then:

```bash
./tools/generate-project.sh
./tools/xcbuild.sh -project Strozz.xcodeproj -scheme StrozzMobile \
  -destination 'generic/platform=iOS Simulator' build
# Substitute an available iPhone or iPad simulator UUID:
./tools/xcbuild.sh -project Strozz.xcodeproj -scheme StrozzMobile \
  -destination 'platform=iOS Simulator,id=<SIMULATOR_UUID>' test
```

`StrozzMobileTests` covers playback lifecycle and layout policy;
`StrozzMobileUITests` covers navigation and themes. Set
`STROZZ_MOBILE_LIVE_TESTS=1` in the scheme's **Test** environment to opt into
bounded real-stream/frame, browse/search, quality, and rotation checks. They
connect anonymously, run muted, and never send chat messages. Set
`STROZZ_MOBILE_LIVE_CHANNEL` to a live channel for the native full-player check;
the test requires native playback rather than treating a compatibility fallback
as a native success.

Both platform targets use `com.thatcube.Strozz` in the new universal App Store
Connect record. This is a separate app from the legacy `com.thatcube.Twozz`
installation, not an in-place update. Twitch sign-in and the optional rewards
connection now sync through encrypted records in your private iCloud database
between devices using the same Apple Account. The existing Fastlane lanes still ship
**tvOS only**. Adding this target does not upload or distribute an iOS build.

## Contributing & development

### Twitch sign-in across devices

Sign in once in the new Strozz app, then open Strozz on another iPhone, iPad, or
Apple TV using the same Apple Account. The connection is fetched on launch and
checked periodically while the app is running. Startup restores local state and
finishes the first iCloud check before offering a new Twitch approval, so the
sign-in screen cannot race and block automatic restoration. **Sign in** also
stays out of Home, account settings, Following, rewards, and chat while that
initial account check is pending; these surfaces show a neutral loading state
instead of briefly suggesting that a returning viewer must sign in again.
An explicit local sign-out still shows its sign-in action normally. **Sign in**
checks for a saved connection first; there is no separate routine "Use iCloud
connection" step. If iCloud is unavailable, an explicit **Sign in with Twitch
instead** action still allows local sign-in. Different Twitch accounts on the
same Apple Account require an explicit choice; Strozz does not silently overwrite
one with the other.

Strozz requests Twitch live video as a guest. Signing in enables account features
such as chat and Following, but does not apply Twitch Turbo to the video. To
watch with Turbo, use the Twitch app or website while signed in.

**Connect rewards** requires a separate Twitch approval for the same Twitch
account. On iPhone/iPad it opens Twitch's prefilled approval link directly and
keeps the connection process alive when you return from the browser. Once
connected, that authorization also syncs. Mobile live playback reports observed
watch time and shows Twitch-provided points/streaks; Twitch remains authoritative
about credit. Preview, paused and background time do not count.

Tokens are cached in device Keychain, with only the access token shared with
Top Shelf. Cloud copies use `CKRecord.encryptedValues` in the private
`iCloud.com.thatcube.Strozz` database; no credential fields have public-database
permissions. **Sign out** affects only this device and suppresses automatic
restoration until the viewer chooses **Sign in** again. **Sign out everywhere**
requires confirmation and writes a cloud sign-out marker that the other devices
observe when connected. It signs out Strozz's synced connections, not unrelated
Twitch apps or browser sessions.

Twitch's device-flow refresh tokens are single-use. A conditional cloud record
update reserves renewal before contacting Twitch, and a rotated pair is saved
locally before publication. Other devices never take over an ambiguous renewal
after an arbitrary timeout. If the renewing device loses connectivity, reopen
Strozz there to finish; if it crashed before saving the new pair, Twitch approval
may be necessary again. Expiry, revoked Twitch permission, or an unavailable
iCloud account can also require attention; the UI reports these rather than
claiming a permanent login.

Automatic sync and validation defer new renewals while the app is inactive or
backgrounded and resume when it becomes active. An admitted renewal holds a
bounded system background task from reservation through credential journaling
and publication; dismissing a caller does not cancel that worker. OAuth exchanges
are single-shot, do not wait for connectivity, and have a 20-second total network
deadline. System expiration, termination, or a lost response can still leave an
ambiguous reservation: neither background protection nor a timeout makes it safe
to reuse the old token.

An unfinished renewal is reported without guessing which device started it.
On Apple TV, choose **Sign in with Twitch** above the Home streams or go to
**Settings → Accounts → Sign In**. The prompt stays available after Refresh,
even if Kick streams are still live or Twitch still looks signed in. QR
codes and approval instructions appear only after Twitch issues a device code,
not while saved-connection recovery is blocked. A fresh approval does not require
signing out everywhere or reusing the uncertain refresh token.
Once Twitch approval has been accepted, dismissing the sign-in screen no longer
cancels its iCloud publication; account changes and explicit sign-out remain fenced.

TV keeps its device-local renewal history in
`Library/Caches/AccountDiagnostics/renewal.json`, using tvOS-supported writable
storage. Mobile uses `Library/Application Support/AccountDiagnostics/renewal.json`.
Both are bounded to 256 events and survive normal app restarts; tvOS may purge
caches under storage pressure, so retrieve TV evidence promptly.
The history records foreground/background transitions, deferred renewal,
unavailable/expired background protection, reservation,
token-exchange, Keychain-journal and cloud-publication stages, pending-publication
recovery, cancellations and sanitized error categories/status codes. Known OAuth
rejection reasons use a fixed allowlist, never arbitrary server text. Random reservation/process IDs correlate
stages; no tokens, account/device identities, activation codes, URLs, response
bodies or error descriptions are recorded. A process ending after an exchange
request without a durable replacement pair remains **ambiguous**, not proof that
Twitch rejected the request. Diagnostics never authorize taking over a reservation.
Existing incidents cannot be reconstructed from events this build did not record.

`Config/StrozzAccounts.ckdb` is the versioned CloudKit schema. Deploy its
Development schema to Production before shipping TestFlight builds. Simulator
tests cover conditional-write contention, account boundaries, pending renewal
and sign-out fencing. Explicit Debug-only probes verify private encrypted
cross-device reads and Keychain access using synthetic data, not Twitch tokens.
Viewing history and VOD progress remain device-local.

Build instructions, the Twitch auth setup, how playback is resolved, versioning,
and release steps all live in **[CONTRIBUTING.md](CONTRIBUTING.md)**. The current
playback architecture, invariants, troubleshooting and targeted checks are in
[`docs/low-latency.md`](docs/low-latency.md).

### Brand assets

Strozz now has its own Apple app identity: `com.thatcube.Strozz`, with
`com.thatcube.Strozz.TopShelfExtension`, App Group `group.com.thatcube.Strozz`,
and Keychain service `com.thatcube.Strozz.watch-rewards`. The new universal
App Store Connect record is `6819913170`; the legacy `com.thatcube.Twozz`
record (`6782643545`, now named **Strozz Old**) and its installed data remain
untouched.

This is a clean replacement installation. Testers install the new TestFlight
app and sign in again; local preferences, history, and saved sessions are not
automatically imported. Separate storage prevents signing out of the new app
from deleting the old app's credentials. Twitch-side follows, points, and
streaks remain attached to the Twitch account. iCloud sign-in sync uses the new `iCloud.com.thatcube.Strozz` container; the old
app does not participate.

The Xcode project, scheme, source module, assets, and repository use Strozz.
Channel links use `strozz://`; the parser also recognizes legacy `twozz://` and
`twizz://` links. With both apps installed, custom-scheme routing can be ambiguous;
use the intended app's own navigation until switching fully to the replacement.
Shared build/cleanup protocol identifiers also stay
unchanged for interoperability. Historical Git branches and commits are not
renamed or rewritten.

The diagnostics CLI defaults to the new app. To inspect a still-installed
legacy build, explicitly pass `--bundle com.thatcube.Twozz`. Keep historical
release archives and receipts associated with their original bundle ID.

### Editing the Strozz logo

Edit [the supplied SVG master](Branding/strozz_logo.svg), not the generated PNGs.
Keep its 1024 × 1024 canvas, top-level `rect` for the purple background and
three `use` elements for the lettering. They share one path in `defs` and
apply the color, diagonal highlights and vertical gloss in order. No font is
required. The [PNG reference](Branding/strozz-reference.png) is an independent
render of the 64 px stem design.

The website uses the SVG directly. The generator renders the full square for
mobile (1024 px) and in-app artwork (132 pt at 1×–3×). For other sizes it hides
the background, renders at 3072 px, crops to the alpha bounds and scales the
letters proportionally with Lanczos. The transparent splash uses 90% of its
width. The tvOS icon matches Plozz's lowercase letter height (90 px on an
800 × 480 tile), not its total width. Strozz's 848-unit wordmark has a 160-unit
lowercase body excluding the tall `t`, so its width is 90 × 848 / 160 = 477 px
(59.625%). Center the full wordmark, then lift it and its shadow by 8 px on
the 480 px tile (proportionally at other sizes) to balance the tall `t`.
The front layer sits above a blurred shadow and opaque purple
back layer. Both Top Shelf banners use a wordmark 1.25 times the banner height
in width. Adjust those proportions in `tools/generate_brand_assets.py`.

To regenerate all catalog variants while preserving their dimensions and layers:

```bash
python3 -m pip install -r tools/requirements-brand-assets.txt
python3 tools/generate_brand_assets.py
python3 -m unittest discover -s tools/tests -p 'test_brand_assets.py'
```

Use `--mobile-only` to regenerate just the iOS icon. The tests compare the
SVG render against the supplied PNG; update the reference only for an intentional
redesign. Commit the master and regenerated catalog images together.

### Go Live Alerts

In-app live-channel alerts are **off by default**, including after updating from
the old opt-out behavior. Strozz asks once on Home after Twitch sign-in: keep
alerts off, enable **All Channels**, or **Choose Channels** individually. You
can change this later under **Settings > Go Live Alerts**.
**Review Options** reopens the introduction without resetting your selections
or making the automatic prompt repeat.

All Channels includes current and future Twitch follows. Turning any channel off
switches to a custom selection of your current follows, with new follows off.
Turning every individual switch back on does not opt into future follows; use
Enable All for that. Search-based bulk actions affect only matching channels.
Turning alerts off also dismisses any pending alerts and clears the queue.

These settings stay on this Apple TV and affect only Strozz's in-app alerts.
Twitch's supported [Get Followed Channels API](https://dev.twitch.tv/docs/api/reference/#get-followed-channels)
does not expose notification-bell preferences, so Strozz does not sync them or
change Twitch notifications on other devices.

### YouTube live-source selection

YouTube playback requires a currently live broadcast, not just a playable HLS
playlist or the `isLiveContent` flag (which remains set on archived streams).
Channel lookups use the primary player response, never arbitrary video IDs from
uploads or recommendations. The native player response must confirm the selected
video ID and current live status before playback. If it cannot, the YouTube
source stays unavailable and Twitch remains selected; an already-selected
YouTube source uses the existing bounded retry and Twitch fallback notice.

### Playback diagnostics

Native playback isolates failed unused quality renditions instead of restarting
a healthy stream. Failures in the active rendition still use bounded recovery.
The retained TV log identifies the failing operation and rendition, including
HTTP status and transport-timing details when available; it never includes
signed playback URLs or credentials.

Live playback lets AVPlayer buffer before starting instead of forcing an
immediate first frame. With **Prefer YouTube** enabled, Strozz gives source
selection up to four seconds before falling back to Twitch; it does not start
Twitch and then automatically interrupt it with a YouTube switch. YouTube uses
an eight-second forward-buffer preference to help absorb short delivery gaps.
Because a buffer preference cannot fetch video that has not aired yet, native
YouTube playback targets a six-second margin behind its available live edge. It does not
automatically seek away the extra headroom gained during a buffering wait. For
simulcasts, three stalls within thirty seconds trigger the existing single fresh
retry, with only two extra seconds of live-edge margin; persistent trouble then
falls back to Twitch instead of repeatedly reloading or adding more delay.
This can add initial loading time in exchange for smoother playback; it cannot
eliminate upstream or network interruptions.
The loading screen clears when AVPlayer starts playing, independently of the
longer startup-health check, so it does not cover video that's already audible.
The in-player stream title stays with the channel across source switches and
playback retries; changing channels clears it before fetching the new metadata.

Closing a live player or channel page refreshes the Home rails and the originating
Following, category, or search list. Returning from a category also refreshes
Browse/Search, and returning from a recording refreshes its channel page.
Visible live cards request fresh thumbnails as soon as you return and every
30 seconds while browsing. The previous picture stays visible until the new
one arrives. Providers may update their source images less often. Thumbnail
refreshes pause behind full-screen playback and don't replace card identities.
The same return-refresh behavior covers iPhone/iPad Home, Browse, categories,
and channel profiles. Stream-card identity follows the streamer, not the
broadcast ID or ranking, so tvOS can retain focus through live-status updates
and reordering. Return refreshes do not force focus back to the first card.
TV Browse grids use the full visible screen as their lazy-loading viewport.
Header and safe-area spacing live inside the scroll content, so partially visible
top or bottom rows do not disappear before reaching the screen edge.

On foreground return, account synchronization and token validation finish before
refreshing Home. Normal restoration has no visible account-status message; only
actual account or refresh errors are shown. Concurrent account recovery waits for the current local update
and reuses a token adopted from iCloud rather than racing its single-use refresh.
A temporary Following failure preserves that account's previous channels and
shows a retryable error; it never replaces them with Trending or marks the failed
attempt as fresh. Trending is for signed-out browsing only. Late or cancelled
requests cannot overwrite a newer refresh or another account's directory.
On Apple TV, an empty or failed Following rail keeps a focusable status/retry
position instead of dropping focus into recommendations. Error details remain
readable in the rail, Remote Up can return to its controls, and retrying preserves
focus. Manual refresh reports **Refresh failed**, not **Refreshed**, when a
Following or recommendation request fails.
On Apple TV, Strozz waits until the app is active to restore the account
before one coordinated Home load. Restoration callbacks do not queue
additional forced loads or repeatedly replace recommendations.
Later account changes and manual refresh still
reload Home. Following's loading indicator finishes when its live cards and
avatars arrive, while category metadata continues for personalization without
keeping the visible row in a loading state. Moving quickly across cards skips
preview requests. Pausing on a live card for two seconds starts a preview.
Sound fades in when video is ready. Turn it off under **Settings → Watching →
Preview Audio**. Fullscreen sound still fades in and out with previews muted.
Selecting a playing preview expands it into the player while
the full-quality stream loads. Back returns live video to the focused card,
where it keeps playing silently until you move away.

On Apple TV, selecting a stream requests exclusive playback audio. If another
app interrupts that initial handoff, Strozz makes one bounded reactivation
attempt; muted panes and deliberate pauses do not repeatedly claim audio.
Later interruptions offer **Resume playback** (also available through the
remote's Play/Pause button) instead of leaving an endless loading indicator.

When you return to a stream, Strozz restarts its stall-detection window rather
than counting time spent in the background as a freeze. An empty buffer or
expired playlist triggers a live-status check and recovery, not a "stream ended"
verdict: that message requires Twitch to confirm the channel is offline.
Leaving while following live also preserves that intent: returning from the
background or a channel page refreshes the current source to its live position,
rather than leaving playback paused at the old point. Brief trips that remain
near live avoid an unnecessary reload. Deliberate pauses, rewinds, and VOD
positions are preserved. "LIVE" means the source's playable live position,
including its normal buffering margin, not zero broadcast/network latency.

On Apple TV, press Play/Pause on a focused live Twitch or Kick card to add or
remove it from multiview, or hold the card and choose **Add to multiview**.
Search shows channels before categories. The **Multiview**
button grows with your selected avatars alongside the page's scrolling controls;
open it to remove streams or start watching once you have at least two. You can
also start or return to multiview from a channel's hold menu. The normal player's
controls let you add the stream you're watching. There is no separate multiview
discovery tab.
Hold Play/Pause from any screen to start or return to your multiview lineup.
A normal press inside playback keeps its usual behavior. If more streams are
needed, a toast reminds you to add them without leaving the current screen.
Back from the wall, or **Browse streams** in its controls, lets you add more
through the same browsing and search actions. The wall pauses while you browse;
**Return to multiview** resumes the same lineup.

Multiview also pauses its wall when Strozz goes into the background. On return, it
re-resolves each pane's live playlist and resumes all streams without changing
the chosen layout, primary stream, or audio selection.

Press Play/Pause on the wall for the bottom **Layout**, **Browse streams**, and
**Done** controls. The native Layout menu offers **Featured** (a large primary
beside smaller streams), **Spotlight** (a large primary above a thumbnail strip),
or **Equal** (equal-sized streams with matching video proportions). Choosing Featured
or Spotlight makes the currently focused stream primary. Hold a secondary stream and choose
**Make primary** in Featured or Spotlight; moving focus changes audio, not the
primary. The hold menu also offers a **Layout** submenu and **Full screen**.
Controls use existing empty space first, moving or reducing the wall only when
needed to keep video unobscured. Back closes the native layout menu, then the
controls, returning focus to the same stream. **Done** closes controls, not multiview.
Videos have 16-point rounded corners. The channel/viewer overlay fades away within
three seconds of inactivity; remote interaction brings it back.
Removing a video shrinks and fades it out while the remaining videos smoothly
move into place. Layout changes keep the same players running and respect Reduce Motion.
When a stream goes offline, small panes use compact channel and remove icon
buttons. Larger panes retain the text labels; both actions remain remote-focusable.
The channel button opens its profile; Back returns to the same wall.

Multiview also uses the normal native live player for every pane. Selecting a
pane zooms that same player and video surface into the single-stream layout
with normal chat and controls; Back returns it to the wall without reconnecting.
Explicit source/quality changes and error recovery remain real playback changes.
Play/Pause opens controls in any wall layout and controls playback when expanded.
Other panes remain live and muted while expanded, with a lower bitrate and
resolution preference: fully hidden peers target up to 360p / 800 kbps, while
visible spotlight thumbnails retain their 480p / 800 kbps preference. Returning
immediately forwards the visible budget to the native producer. A newly visible
pane can use fresh measured bandwidth and sufficient buffer without the normal
upgrade-vote delay; ordinary bandwidth-driven changes keep their hysteresis.
This does not restart players or seek the playhead. Actual decoded HD can still
take several seconds to return, so hidden panes are not deliberately forced down
to 160p. These are adaptive preferences, not re-encoding: a
Source-only feed or decode-recovery override can exceed the requested thumbnail
budget. The selected pane, player item, and AVKit surface are retained; a normal
layout transition does not create an extra decoder.

An ended multiview stream shows the channel name and **Went offline**, including
in spotlight thumbnails. Genuine load failures remain distinct. Offline requires
a definitive live-status response, including after a failed native player item
has been removed; network errors or an unknown status never imply offline.
Select on the focused unavailable pane retries it, without a mouse-only "click"
instruction or moving focus to hidden single-player controls.

The TV latency readout shows numeric seconds behind the available live edge
(for example, **3.18s**), including the normal playback cushion rather than
replacing small values with "Live." It shares the viewer-count and uptime font
size and weight, respects the existing **Latency Readout** toggle, and hides
with the playback controls. Native measurements compare dates on the same
source clock; raw timestamp age can include upstream delay or clock offset and
remains in Diagnostics. Mobile's separate Live/Behind transport status is
unchanged.

Chat's timed read pause releases its frozen snapshot when the countdown ends;
collapsing chat or changing channels also resets scrolling state. The live list
follows a permanent bottom anchor as its bounded message buffer rotates. While
following live, it fully lays out a viewport-sized tail rather than relying on
lazy row-height estimates that can leave a blank panel after emotes resize.
Pausing or scrolling still exposes the full retained history.
On Apple TV, chat reading owns the remote: left/right input and trackpad motion
cannot seek the video while chat is focused or scrolling. Return to the playback
controls and press Up to use the timeline again.
Playback controls stay mounted while chat enters or leaves scrolling, so returning
to the message field does not briefly focus the quality or channel button.
Twitch chat checks the join handshake and sends a heartbeat every thirty seconds
after joining. A missing join acknowledgement, failed send, missing heartbeat
reply, or server reconnect request enters the existing backoff/rejoin loop
without clearing visible messages. Quiet channels do not trigger recovery just
because nobody is chatting.
When playback catches up to live, queued chat is retimed to the shorter video
delay and its release task wakes for the earliest pending message. Foreground
return also rechecks pending deadlines, so an old pre-suspension sync delay
cannot hold newer chat behind a sleeping task.

While a channel is open, its 7TV emote set is rechecked every minute, including
during VOD chat replay. Newly added emotes update messages already on screen.
Exact emote names take priority over punctuation trimming, so channel aliases
such as `!boost` render on both TV and mobile.
Successful provider catalogs are cached separately; failed requests are retried
without discarding known emotes or caching an outage as an empty catalog.
Playback diagnostics include catalog size and pending-retry state, not emote
names or chat text.

### Following channels

Open a Twitch channel page on Apple TV, iPhone, or iPad and choose **Follow**.
Choose **Following** to unfollow, with confirmation. This changes your Twitch
account, not a device-local favorites list. Your own channel has no follow button.

Following requires both the normal Twitch sign-in and the same-account
**Twitch Rewards** connection; the button opens the existing rewards connection
flow when needed. Twitch removed public follow/unfollow APIs in 2021, so changes
use its unofficial TV-client endpoint. Strozz confirms the result through the
official followed-channels API before updating the button and refreshing
Following. Rejected or unconfirmed changes show an error rather than a false
success. New follows do not automatically enable Twitch notification bells.

### Twitch rewards and polls (experimental)

In **Settings > Accounts > Twitch Rewards**, connect watch rewards using
the same Twitch account as your normal Strozz login. This is a separate,
unofficial Twitch TV device-code connection: approve it on Twitch's activation
page using your phone. Strozz never asks for your password. The rewards session
is cached in a device-only Keychain item, never preferences or Top Shelf, and
shared through encrypted private iCloud records. Disconnecting removes the
rewards connection from synced Strozz devices; it does not sign out the normal
Twitch account or revoke unrelated Twitch sessions.

When connected, Strozz reports one minute only after observing a minute of
advancing, visible Twitch live playback. Pauses, buffering, seeking, background
time, previews, YouTube playback, and VODs do not count. In multiview, only the
selected audio pane is reported; opening the full player stops reporting the
underlying grid. Changing channels or player items starts a fresh measurement.
It does not farm unseen channels or share announcements.

The gift button in the live Twitch player opens **Polls & Rewards** without
leaving the video. View your channel-point balance, cast one free vote in the
current poll, or redeem streamer rewards, highlighted messages, and random,
chosen, or modified emote unlocks. Each redemption requires confirmation;
Strozz rechecks the current price, availability, and balance before submitting.
Bits purchases, paid poll votes, predictions, and sub-only-message redemptions
are not supported. Rewards marked **Available on Twitch** cannot be redeemed
from Strozz.

**Collect watch bonuses** is enabled with the rewards connection and can be
turned off in Accounts. It claims only Twitch-provided bonuses during observed,
advancing playback, using the same visibility and multiview rules above.
Opening the rewards menu alone never claims a bonus or spends points.
Balances and successful actions come from Twitch acknowledgements, not local
estimates. If a result is unconfirmed, check Twitch before retrying.

The player controls show the watch-streak count returned by Twitch. A missing
milestone is shown as awaiting Twitch, never as a locally invented streak.
An accepted watch report is **not** proof that Twitch credited it: eligibility
and streak updates remain Twitch's decision. The integration can stop working
if Twitch changes its private endpoints; errors are surfaced instead of
silently claiming success. Twitch TV sessions may have no scheduled expiry
(`expires_in: 0`); Strozz still validates them on first use after launch and
hourly during viewing. Expired or revoked rewards sessions require reconnecting.

Strozz keeps a bounded, local JSONL playback log in its app cache so lag reports
can be examined after the fact. Logging samples playback state about every two
seconds and records noteworthy state changes, stalls, access/error-log updates,
seeks, and recovery actions. Multiview budget events record the old and applied
resolution/bitrate limits and whether the pane is expanded. It is diagnostic
observation only; enabling it does not change playback tuning. Samples also
include chat connection/read-pause flags, message-buffer counts, time since the
last IRC frame, and reconnect
counts/reasons, current sync delay, and queued release/wake deadlines; they do
not include chat text or chat participants. Watch-rewards diagnostics record
report acknowledgements and server-returned streak counts, never access tokens
or activation codes.

Native playback also records segment-boundary decode/presentation clocks,
the first audio clock, packet IDs and codec profile/level when available, plus
served rendition changes and their program-date mapping. Before changing active
rendition or stopping an engine, it saves bounded recent rendition state; Debug
builds additionally retain the last 16 resource-request timings. This is metadata only, not a media recording;
signed URLs, credentials and headers are excluded.
Native decoded-frame pulls also record paired begin/end events so a media-service
reset can be correlated with sampling without changing or disabling the sampler.

Pull the retained logs from the paired Apple TV and summarize the current or
most recent session:

```bash
python3 tools/playback-diagnostics.py pull --device <device-id>
```

Select a paired Apple TV with `--device` or the `STROZZ_DEVICE_ID` environment
variable. The default bundle is `com.thatcube.Strozz`. Every pull goes into a new
UTC-stamped directory under the gitignored `playback-diagnostics/` directory:

```bash
python3 tools/playback-diagnostics.py pull \
  --device <device-id> --bundle com.thatcube.Strozz
python3 tools/playback-diagnostics.py pull --device <device-id> --session <session-uuid> --json
```

Previously pulled data can be analyzed without Xcode or a connected device:

```bash
python3 tools/playback-diagnostics.py analyze playback-diagnostics/<timestamp>
python3 tools/playback-diagnostics.py analyze <file.jsonl> --session <session-uuid>
python3 tools/playback-diagnostics.py analyze playback-diagnostics/<timestamp> --all --json
```

By default, analysis uses `latest-session.json`, or the session containing the
newest record when no manifest is available. `--all` reports retained sessions
separately; sessions are never silently combined. A copied, incomplete final
JSON line is warned about and ignored, while completed corrupt lines and unknown
schema versions fail analysis. Sequence gaps, dropped telemetry, reclaimed
rotation parts, bounded native access/error-log backlog skips, and sessions that
are still active are marked as partial evidence.

The cache retains at most eight 4 MiB files across all sessions (about 32 MiB)
and tvOS may reclaim it. Pane writers coordinate retention and protect each
other's open files, including a quiet or hidden pane; one stream's rotation must
not erase another stream's active diagnostics. File-capacity exhaustion is
reported rather than exceeding the shared limit. It does not contain OAuth
credentials, full URLs, request headers, server IP addresses, AVPlayer session
IDs, SDK localized error
prose, or error comments. Failures retain only structured evidence such as
error domain/code, AVPlayer error-log status code, and an explicit HTTP status
when AVFoundation includes one. YouTube resolution records the client/version
and sanitized failure category, never visitor context or response bodies. Public channel names and
viewing timestamps do appear. The pull/analyze tool reads locally and never uploads logs.

#### Automatic TestFlight reports

TestFlight builds automatically send playback diagnostics to the dedicated
`strozz` Sentry project. No opt-in is required for beta builds. App Store builds
do not enable remote reporting. Development builds require the explicit launch
environment `STROZZ_SENTRY_DEVELOPMENT=1`; simulators and ordinary tests do not
upload. `STROZZ_SENTRY_VERIFICATION=1` is reserved for the explicit synthetic
delivery check.
For an explicitly opted-in local device installation, build with
`STROZZ_DEVELOPMENT_DIAGNOSTICS=YES` to keep development reporting enabled on
normal launches without passing an environment flag each time. The setting is
baked into that installed build, defaults to `NO`, and cannot enable uploads in
App Store builds or ordinary simulators.

Each watched stream, including every multiview pane and mobile playback, has
its own session ID and bounded recent metadata history. Healthy sessions send
start/end summaries and at most one periodic health log per minute. Errors and
significant stalls send an incident with up to 128 recent records, bounded to
64 KiB of encoded history. One noisy pane cannot consume another pane's
per-stream allowance. Identical incidents are coalesced for 30 seconds; limits
of 12 incidents per stream and 120 per app per minute prevent an error loop from
flooding the service. Coalesced incidents and omitted records are counted rather
than presented as complete evidence.

Media transfers also record response/first-byte timing, time since the last body
bytes, delivered byte/chunk counts, HTTP status, connection reuse/protocol and
DNS/connect/TLS durations when URLSession supplies them. Consumer backpressure
is counted separately so time spent waiting on Strozz's parser is not mistaken
for a stalled network. These metadata-only summaries work for both Native
controlled and passthrough playback in Release builds; URLs, headers and
network addresses are not included. Missing timing phases stay unknown.

After an incident, the next observed playback progress or session close within
two minutes can attach a second bounded history checkpoint to the same Sentry
issue. It includes late transfer details and reconnect/alignment/progress events,
with an explicit progress-versus-session-ended outcome. Starting a reconnect or
interrupting a stall record is not itself proof of successful recovery. These
checkpoints share the existing incident rate limits.

Reports include public channel names, viewing timestamps, app/platform/build,
quality, buffers, clock/frame progress, structured error codes and recovery
actions. They never include chat content, viewer identities, account credentials,
signed URLs, headers, network addresses, screenshots, video or audio recordings.
Sentry's automatic network/UI breadcrumbs, HTTP error capture, screenshots,
view hierarchy and profiling/tracing are disabled. Crash collection remains
enabled, with sanitized playback context.

Reporting runs on a bounded background queue, independently of the local cache,
so a reclaimed/full local log does not disable remote incident collection.
Sentry queues envelopes for offline delivery and retry, retaining at most 128
cached envelopes. This is not unlimited history: tvOS cache reclamation,
extended offline use, server filtering or account quotas can still lose data.
Client discard reports and explicit omission counts must be checked before
treating an incident as a complete record.

YouTube simulcasts use the native-HLS client shared with YouTube-only playback
and captions. Startup respects AVPlayer's native buffering wait; a stall
notification does not force an empty-buffer YouTube item to restart immediately.
The obsolete Android VR client and silent web-manifest fallback
are not used. A terminal media error (even when the item still reports ready),
or 20 seconds without clock progress while playback is intended, triggers one
fresh YouTube resolution. Automatic attempts are at least 10 seconds apart.
If that attempt also fails, the player refreshes the Twitch source and shows a
brief, non-focusable notice. It does not change the saved YouTube preference or
automatically switch back during that channel visit; the source picker remains
available for a deliberate retry.

Interpret summaries cautiously. Distinguish playlist/resource-loader timings
from completed upstream media-transfer metrics. AVPlayer access-log throughput
is a coarse cumulative estimate and can measure localhost rather than the CDN;
it is not an instantaneous network-capacity test. Low buffer, bitrate
differences, dropped frames, healthy-buffer waits, decode freezes, controller
interventions, and thermal state can support hypotheses but do not prove a root
cause. Rates cover the retained record window; initial cumulative values in a
partial tail are treated as baselines, so its counter deltas are lower bounds.
`recovery_completed` describes the recovery task returning
(`load_returned`, `load_failed`, or `offline`); later clock/frame progress is the
health evidence. `first_clock_progress` confirms clock movement.
Stall notifications and AVPlayer's reset-aware stall counter are reported
separately from clock-classified episodes, not added together. Repeated short
hiccups can fall below the four-second clock threshold, so zero classified
episodes does not mean playback was uninterrupted.
`first_video_output_frame` is currently native-Twitch-only, may be up to one
watchdog interval late, and records an observed pixel buffer rather than proof
that a picture was rendered on screen. A seek callback arriving after the
15-second `seek_deadline_exceeded` event confirms only that the target callback
landed, not that a picture rendered. The proxy's last failure status, error code,
and monotonic uptime remain in samples after a later success so the failure is
not mistaken for the latest request.

## Donate

Strozz is free and open source, and it always will be. There's no paywall, no
ads, and no obligation to give anything.

If the app has been useful to you and you'd like to chip in toward its upkeep —
things like the Apple Developer Program fee and time spent maintaining it —
donations are welcome and genuinely appreciated. Anything is plenty, and not
donating is completely fine too.

**[Donate via GitHub Sponsors](https://github.com/sponsors/thatcube)** — one-time
or recurring, whatever suits you.

## Credits

Strozz is an unofficial, non-commercial Twitch client. It is **not affiliated
with, endorsed by, or sponsored by** Twitch Interactive, Inc. or Amazon. Twitch
is a trademark of its owner.

Third-party emote support is provided through the public [7TV](https://7tv.app),
[BetterTTV](https://betterttv.com), and [FrankerFaceZ](https://www.frankerfacez.com)
services, and belongs to them.

## License

[MIT](LICENSE) © 2026 thatcube

<!-- app-family:start -->
<!-- Generated by https://github.com/brandomoore/brando — edit apps.json there, not this block. -->

---

<p align="center"><b>More open source</b></p>

<p align="center">
  <a href="https://github.com/brandomoore/Hozz" title="Hozz — Apple Health, exported to storage you own"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/brandomoore/brando/main/logos/lockups/hozz-dark.svg" /><img src="https://raw.githubusercontent.com/brandomoore/brando/main/logos/lockups/hozz-light.svg" height="40" alt="Hozz" /></picture></a>
  &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;
  <a href="https://github.com/brandomoore/Mozz" title="Mozz — Your music, wherever it lives"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/brandomoore/brando/main/logos/lockups/mozz-dark.svg" /><img src="https://raw.githubusercontent.com/brandomoore/brando/main/logos/lockups/mozz-light.svg" height="40" alt="Mozz" /></picture></a>
  &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;
  <a href="https://github.com/brandomoore/Plozz" title="Plozz — Movies &amp; TV on Apple TV, iPhone &amp; iPad"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/brandomoore/brando/main/logos/lockups/plozz-dark.svg" /><img src="https://raw.githubusercontent.com/brandomoore/brando/main/logos/lockups/plozz-light.svg" height="40" alt="Plozz" /></picture></a>
  &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;
  <a href="https://github.com/brandomoore/strozz" title="Strozz — Twitch on Apple TV, with real emotes"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/brandomoore/brando/main/logos/lockups/strozz-dark.svg" /><img src="https://raw.githubusercontent.com/brandomoore/brando/main/logos/lockups/strozz-light.svg" height="40" alt="Strozz" /></picture></a>
</p>

<p align="center">
  <a href="https://brando.page">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/brandomoore/brando/main/logos/brando-white.svg" />
      <img src="https://raw.githubusercontent.com/brandomoore/brando/main/logos/brando-black.svg" height="22" alt="Brandon Moore" />
    </picture>
  </a>
</p>
<!-- app-family:end -->
