// Check the curated catalog every run. Rotate through whole creators from the
// weekly directory so adding thousands of candidates doesn't multiply API cost.
import { readFile, writeFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

const channelLimit = 120;
const requestLimit = 160;
const videosPerChannel = 5;
const maxAge = 30 * 86400_000;
const channelID = /^UC[A-Za-z0-9_-]{22}$/;

async function api(path, params) {
  const url = new URL(`https://www.googleapis.com/youtube/v3/${path}`);
  url.search = new URLSearchParams(params);
  const res = await fetch(url, {
    headers: { "X-Goog-Api-Key": process.env.YOUTUBE_API_KEY },
    signal: AbortSignal.timeout(15_000),
  });
  const data = await res.json();
  if (!res.ok) {
    const reason = data.error?.errors?.[0]?.reason;
    if (path === "playlistItems" && ["playlistNotFound", "playlistItemsNotAccessible", "playlistForbidden"].includes(reason)) {
      return [];
    }
    throw new Error(`YouTube ${path}: HTTP ${res.status} (${reason})`);
  }
  if (!Array.isArray(data.items)) throw new Error(`Missing ${path} response`);
  return data.items;
}

async function batched(request, path, part, ids) {
  const result = new Map();
  for (let i = 0; i < ids.length; i += 50) {
    const batch = ids.slice(i, i + 50);
    for (const item of await request(path, { part, id: batch.join(",") })) {
      if (batch.includes(item.id)) result.set(item.id, item);
    }
  }
  return result;
}

function creatorLinks(descriptions) {
  const twitch = new Set(), kick = new Set();
  const urls = descriptions.join("\n").matchAll(/(?:^|[\s([])(?:https?:\/\/)?(?:www\.|subs\.(?=twitch\.tv))?(twitch\.tv|kick\.com)\/([\w-]+)\/?(?=[?#\s)\]]|$)/gi);
  for (const [, host, name] of urls) {
    (host.toLowerCase() === "twitch.tv" ? twitch : kick).add(name.toLowerCase());
  }
  return { twitch, kick };
}

function isLive(video, now) {
  const details = video.liveStreamingDetails;
  return video.snippet.liveBroadcastContent === "live" && !details?.actualEndTime
    && Date.parse(details?.actualStartTime) <= now;
}

export async function generate(catalog, directory, previous, now, load = api) {
  if (!directory.youtube.length && Object.keys(previous.confirmed ?? {}).length) {
    throw new Error("Missing creator directory");
  }
  let requests = 0;
  const request = (path, params) => {
    if (++requests > requestLimit) throw new Error("YouTube refresh request budget exceeded");
    return load(path, params);
  };
  const curated = new Map();
  for (const entry of catalog.channels) {
    const login = entry.twitchLogin.trim().toLowerCase();
    let id = entry.youtubeChannelId?.trim();
    if (!id && entry.youtubeHandle) {
      const items = await request("channels", { part: "id", forHandle: entry.youtubeHandle.replace(/^@/, "") });
      id = items[0]?.id;
    }
    if (!/^[a-z0-9_]{1,25}$/.test(login) || curated.has(login) || !channelID.test(id)) {
      throw new Error(`Invalid or duplicate curated channel for ${login}`);
    }
    curated.set(login, id);
  }
  const reserved = new Set(curated.values());
  if (!reserved.size || reserved.size !== curated.size) throw new Error("Empty or ambiguous curated catalog");
  // Budget for a playlist per channel plus full batches of profiles and videos.
  let limit = channelLimit;
  while (requests + limit + Math.ceil(limit / 50) + Math.ceil(limit * videosPerChannel / 50) > requestLimit) limit--;
  if (reserved.size > limit) throw new Error("Curated catalog exceeds the refresh budget");
  const eligible = directory.youtube.filter(({ login, ids }) =>
    !curated.has(login) && ids.length && ids.length <= limit - reserved.size
    && ids.every(id => channelID.test(id) && !reserved.has(id)));
  const confirmed = new Map();
  for (const { login, ids } of eligible) {
    const saved = previous.confirmed?.[login];
    if (saved && ids.includes(saved.id) && Number.isFinite(saved.at) && saved.at <= now && now - saved.at < maxAge) {
      confirmed.set(login, saved);
    }
  }

  // A persistent cursor makes progress even when scheduled runs are delayed.
  const start = Math.max(0, eligible.findIndex(entry => entry.login > (previous.through ?? "")));
  const batch = [];
  const ids = [...reserved];
  for (const entry of eligible.slice(start)) {
    if (ids.length + entry.ids.length > limit) break;
    ids.push(...entry.ids);
    batch.push(entry);
  }
  const profiles = await batched(request, "channels", "snippet", batch.flatMap(entry => entry.ids));
  const uploads = new Map();
  for (const id of ids) {
    const items = await request("playlistItems", {
      part: "contentDetails", maxResults: String(videosPerChannel), playlistId: `UU${id.slice(2)}`,
    });
    uploads.set(id, items.map(item => item.contentDetails?.videoId).filter(Boolean));
  }
  const details = await batched(request, "videos", "snippet,liveStreamingDetails", [...new Set([...uploads.values()].flat())]);
  const videos = id => uploads.get(id).map(key => details.get(key)).filter(v => v?.snippet?.channelId === id);
  for (const { login, ids, kick } of batch) {
    const streaming = [];
    for (const id of ids) {
      const descriptions = [profiles.get(id)?.snippet?.description];
      let latest = 0;
      for (const video of videos(id)) {
        const started = Date.parse(video.liveStreamingDetails?.actualStartTime);
        const at = isLive(video, now) ? now : Date.parse(video.liveStreamingDetails?.actualEndTime);
        if (!(started <= at && at <= now && now - at < maxAge)) continue;
        descriptions.push(video.snippet.description);
        latest = Math.max(latest, at);
      }
      if (!latest) continue;
      const links = creatorLinks(descriptions);
      if (links.twitch.size !== 1 || !links.twitch.has(login)) {
        if (confirmed.get(login)?.id === id) confirmed.delete(login);
        continue;
      }
      const linkedKick = kick && links.kick.size === 1 && links.kick.has(kick);
      streaming.push({ id, at: latest, ...(linkedKick && { kick }) });
    }
    if (streaming.length === 1) confirmed.set(login, streaming[0]);
    else if (streaming.length > 1) confirmed.delete(login);
  }

  // Only curated channels are polled every run. A rotating discovery sample
  // must never become a stale live indicator for a learned channel.
  const streams = {};
  for (const id of reserved) {
    const video = videos(id).find(video => isLive(video, now));
    if (!video) continue;
    const count = video.liveStreamingDetails?.concurrentViewers;
    streams[id] = { live: true, viewers: count == null ? null : Number(count),
      videoId: video.id, title: video.snippet.title ?? null };
  }
  const map = Object.fromEntries([...curated, ...Array.from(confirmed, ([login, entry]) => [login, entry.id])]);
  return {
    snapshot: { generatedAt: new Date(now).toISOString(), streams },
    aliases: { map },
    state: { through: batch.at(-1)?.login ?? "", confirmed: Object.fromEntries(confirmed) },
    requests,
  };
}

export function kickAliases(seed, directory, state) {
  const map = new Map(Object.entries(seed));
  const reserved = new Set(map.values());
  for (const { login, kick } of directory.youtube) {
    if (kick && state.confirmed[login]?.kick === kick && !map.has(login) && !reserved.has(kick)) {
      map.set(login, kick);
    }
  }
  return Object.fromEntries(map);
}

async function main() {
  if (!process.env.YOUTUBE_API_KEY) throw new Error("YOUTUBE_API_KEY missing; retaining published data");
  const read = async path => JSON.parse(await readFile(path, "utf8"));
  const catalog = await read("tools/youtube-live/channels.json");
  const directory = process.env.CREATOR_DIRECTORY_INPUT
    ? await read(process.env.CREATOR_DIRECTORY_INPUT) : { youtube: [] };
  const previous = process.env.DISCOVERY_INPUT ? await read(process.env.DISCOVERY_INPUT) : {};
  if (process.env.CREATOR_DIRECTORY_INPUT && !directory.youtube.length) throw new Error("Empty creator directory");
  const { snapshot, aliases, state, requests } = await generate(catalog, directory, previous, Date.now());
  const seed = await read("Strozz/Resources/KickAliases.json");
  const kick = kickAliases(seed.map, directory, state);
  await writeFile(process.env.KICK_ALIASES_OUTPUT ?? "kick-aliases.json",
    JSON.stringify({ version: 1, generatedAt: snapshot.generatedAt, source: "creator-directory", map: kick }));
  await writeFile(process.env.YOUTUBE_LIVE_OUTPUT ?? "youtube-live.json", JSON.stringify(snapshot));
  await writeFile(process.env.TWITCH_YOUTUBE_ALIASES_OUTPUT ?? "twitch-youtube-aliases.json", JSON.stringify(aliases));
  await writeFile(process.env.DISCOVERY_OUTPUT ?? "youtube-discovery.json", JSON.stringify(state));
  console.log(`${Object.keys(aliases.map).length} YouTube links, ${Object.keys(kick).length} Kick links, ${Object.keys(snapshot.streams).length} live in snapshot, ${requests} API calls.`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
