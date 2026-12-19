# Creator links and YouTube live snapshot

GitHub Actions publishes three small files to the `data` branch for tvOS and iOS:

- `youtube-live.json` — which tracked YouTube channels are live right now and
  their concurrent viewers. Downloaded by `YouTubeLiveSnapshotService`.
- `twitch-youtube-aliases.json` — Twitch login → YouTube channel ID. Downloaded
  by `TwitchYouTubeAliasService`.
- `kick-aliases.json` — Twitch login → Kick slug. Downloaded by `KickAliasService`.

## Why a backend (not per-device API calls)

YouTube Data API quota is **per Google Cloud project** — shared by every user of
the app, not per device or per IP. So if each Apple TV called the API directly,
thousands of users would exhaust the daily quota instantly. Instead, this job
checks a shared catalog. Neither the directory sources nor the job receive
anyone's follows or watch history. Home does not wait for discovery. The apps
cache the alias files, check for updates daily, and can check a linked
channel's public live page for visible cards and active chat. A linked channel
ID must match the live player, not a recommendation. Saved player links take
precedence over automatic discovery.

## How discovery works

Weekly, `tools/creator-directory/generate.mjs` joins CC0 account identifiers from
[Wikidata](https://www.wikidata.org/) and [Verified Handles](https://verifiedhandles.org/).
The latter also imports Wikidata, so agreement isn't independent confirmation.
The job rejects conflicting owners and checks public Twitch profile links.
Kick requires one matching Kick link; `Strozz/Resources/KickAliases.json` reserves
manually verified pairs. `creator-directory.json` contains YouTube candidates,
not verified links. The apps never fetch it or the `youtube-discovery.json` cursor.

Every 30 minutes, `generate.mjs` checks the curated catalog and rotates through
whole creators, up to 120 channels total. It uses `channels.list` for handles,
`playlistItems.list` for five recent uploads per channel, and `videos.list`
in batches of 50. A candidate needs its own live or recently ended broadcast
and either a matching Twitch profile link or a broadcast description linking
back to the Twitch login. Multiple qualifying channels are left unresolved.
Learned links expire after 30 days without broadcast evidence. Only curated
channels contribute to the live snapshot; a replay never counts as live.
Missing directory entries, private broadcasts and infrequent streams can be missed.

The job caps all YouTube requests at 160 one-unit calls per run (7,680 for
48 runs, against the default 10,000 daily quota). Manual runs share that quota.
There is no paid directory, model inference or per-device API key.

## Setup

1. Create a Google Cloud project, enable **YouTube Data API v3**, make an **API
   key** (no OAuth needed — this reads only public live data).
2. Add it as a repo secret named **`YOUTUBE_API_KEY`**.
3. Populate `channels.json` with dual-platform streamers (see the `_comment`).
4. The workflows use the existing `data` branch. Only `main` publishes.
   Dispatch **Refresh YouTube live snapshot** on a feature branch to try both
   generators without publishing. A missing key or failed refresh leaves
   published files intact. Before the first directory import, the snapshot
   uses just the curated catalog.

Run offline checks with Node 22:

```sh
node --test tools/creator-directory/*.test.mjs tools/youtube-live/*.test.mjs
```

## Catalog format

```json
{
  "channels": [
    { "twitchLogin": "somestreamer", "youtubeHandle": "@SomeStreamer" },
    { "twitchLogin": "another", "youtubeChannelId": "UCxxxxxxxxxxxxxxxxxxxxxx" }
  ]
}
```

Verify each row maps to the **same person** on both platforms before adding it.
Both apps bundle `channels.json`. Include a verified `youtubeChannelId` to
enable viewer counts and merged chat before the next catalog download.
Handle-only entries require the scheduled job to resolve the ID. Downloaded
IDs override individual entries without dropping other bundled creators.
