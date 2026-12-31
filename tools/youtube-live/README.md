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
[Wikidata](https://www.wikidata.org/) by item, not by similar names.
The job rejects conflicting owners. `creator-directory.json` contains candidates,
not verified links. The apps download this public file independently of Home's
first load. For visible Twitch cards without a known link, they can check up to
four candidate channels per creator. Only one live player with the expected
channel ID and an unambiguous Twitch backlink in its own description can add
viewers. Chat reuses that verified result for five minutes. If an automatic
YouTube link is missing or fails its live check, the player can check the other
candidates without changing video or overriding a saved selection.
The `youtube-discovery.json` cursor and rolling public profiles stay server-side.

Home also reads Twitch social links in the stream directory request. A direct
Kick link can connect different logins. For unresolved same-login overlaps,
Home checks the Kick profile after showing the directory and requires the same
published YouTube identity on both profiles. No name-only merges are allowed.

On a 30-minute schedule, `tools/creator-directory/popular.mjs` samples global
and English Twitch streams, the top 12 Twitch categories, the first 100 Kick
streams and YouTube's public Live page. It retains public Twitch profile links
for 30 days and resolves up to 24 YouTube handles per run. A failed ranking
can reuse yesterday's sample for up to 24 hours. Rankings are not proof.

Some hosted runs receive rankings but no profile links. `profile-seed.json`
contains public links, including reciprocal channel IDs found during audits.
Each run takes the newer profile per login from the seed and rolling state.
The original timestamps, expiry and broadcast verification rules still apply.
To regenerate the seed from a current weekly directory:

```sh
CREATOR_DIRECTORY_INPUT=creator-directory.json POPULAR_OUTPUT=tools/creator-directory/profile-seed.json node tools/creator-directory/popular.mjs
```

`generate.mjs` checks pinned channels first, then spends up to two thirds
of the remaining slots on ranked candidates, interleaving all three providers.
The remaining slots rotate through whole creators, up to 120 channels total.
Curated rows marked `"rotate": true` share the ranked and rotating slots
instead of occupying a slot every run. Their IDs remain reserved and their
aliases stay published even when their live status isn't checked.
It uses `channels.list` for profiles,
`playlistItems.list` for five recent uploads per channel, and `videos.list`
in batches of 50. A candidate needs its own live or recently ended broadcast
and a link back to one matching Twitch account in the YouTube channel or
broadcast description. Kick links can come from a unique Twitch profile link,
a same-login overlap with a shared YouTube account, or a directory match
corroborated by a single Kick link in YouTube descriptions.
`Strozz/Resources/KickAliases.json` reserves manually verified pairs.
Multiple qualifying channels are left unresolved.
Learned YouTube links expire after 30 days without broadcast evidence. Only
freshly checked curated or verified priority channels contribute to the live snapshot.
Missing directory entries, private broadcasts and infrequent streams can be missed.

Scheduled runs cap YouTube Data API requests at 160 one-unit calls per run
(7,680 for 48 runs, against the default 10,000 daily quota). Manual runs share
that quota. Only select **backfill** on a manual dispatch with enough headroom:
it checks up to 4,500 channels, ten uploads each, with a 5,500-call ceiling
including retries. This replaces, rather than supplements, that run's normal
batch. A preview produces the same artifacts but does not update `data`.
Backfill starts at the beginning regardless of the rotation cursor. Set
`through` to stop after a specific Twitch login. Unchecked entries retain
their existing expiry. `verified-seed.json` contains timestamped broadcast
evidence from verification previews and manual audits. It bootstraps the first
rolling state. Later runs keep those IDs in the candidate rotation even when
the creator drops out of the rankings. This never renews a verification or
restores a rejected alias without fresh evidence.

For a ranked audit, record the ranking window and check each Twitch profile's
social links and panels. Resolve YouTube links to canonical channel IDs and
check the Live tab, not just uploads. Compare the broadcast owner and Twitch
backlink or matching Twitch archives. Keep secondary feeds, shared channels
and unresolved matches separate. For Kick, require a creator-published link
or corroborate the account with shared social links or matching broadcast
titles and start times. A matching name or badge alone is insufficient.
Record unavailable lookups separately
from channels with no recent broadcasts.

For a wider local profile seed, add `--wide` to the command above. It samples
30 streams in each of the top 30 Twitch categories, resolves up to 350 handles
and carries forward unexpired public links from the existing seed.
There is no paid directory, model inference or per-device API key.

## Setup

1. Create a Google Cloud project, enable **YouTube Data API v3**, make an **API
   key** (no OAuth needed — this reads only public live data).
2. Add it as a repo secret named **`YOUTUBE_API_KEY`**.
3. Populate `channels.json` with dual-platform streamers (see the `_comment`).
4. The workflows use the existing `data` branch. Only `main` publishes.
   Dispatch **Refresh YouTube live snapshot** on a feature branch to collect a
   `creator-preview` artifact without publishing. A missing key or failed refresh
   leaves published files intact.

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
