// Check pinned channels every run. Rotate through whole creators from the
// weekly directory so adding thousands of candidates doesn't multiply API cost.
import { readFile, writeFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import { setTimeout as delay } from "node:timers/promises";
import { collect, prioritize, withProfileSeed } from "../creator-directory/popular.mjs";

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
    throw Object.assign(new Error(`YouTube ${path}: HTTP ${res.status} (${reason})`), { status: res.status });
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

export async function generate(catalog, directory, previous, now, load = api, backfill = false, end = "") {
  const channelLimit = backfill ? 4500 : 120;
  const requestLimit = backfill ? 5500 : 160;
  const videosPerChannel = backfill ? 10 : 5;
  if (!directory.youtube.length && Object.keys(previous.confirmed ?? {}).length) {
    throw new Error("Missing creator directory");
  }
  let requests = 0;
  const request = async (path, params) => {
    for (let attempt = 0; ; attempt++) {
      if (++requests > requestLimit) throw new Error("YouTube refresh request budget exceeded");
      try {
        return await load(path, params);
      } catch (error) {
        const transient = error.name === "TimeoutError" || error instanceof TypeError
          || error.status === 429 || error.status >= 500;
        if (!backfill || !transient || attempt >= 2) throw error;
        await delay(1000 * 2 ** attempt);
      }
    }
  };
  const curated = new Map();
  const rotating = [];
  const ids = [];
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
    if (entry.rotate) rotating.push({ login, ids: [id] });
    else ids.push(id);
  }
  const reserved = new Set(curated.values());
  if (!reserved.size || reserved.size !== curated.size) throw new Error("Empty or ambiguous curated catalog");
  // Budget for a playlist per channel plus full batches of profiles and videos.
  let limit = channelLimit;
  while (requests + limit + Math.ceil(limit / 50) + Math.ceil(limit * videosPerChannel / 50) > requestLimit) limit--;
  const remaining = limit - ids.length;
  if (remaining < 0 || (rotating.length && !remaining)) throw new Error("Curated catalog exceeds the refresh budget");
  const eligible = directory.youtube.filter(({ login, ids }) =>
    !curated.has(login) && ids.length && ids.length <= remaining
    && ids.every(id => channelID.test(id) && !reserved.has(id)));
  const confirmed = new Map();
  for (const { login, ids } of eligible) {
    const saved = previous.confirmed?.[login];
    if (saved && ids.includes(saved.id) && Number.isFinite(saved.at) && saved.at <= now && now - saved.at < maxAge) {
      confirmed.set(login, saved);
    }
  }

  // Leave at least a third of the remaining budget for the long tail.
  if (end && (!backfill || !/^[a-z0-9_]{1,25}$/.test(end))) throw new Error("Invalid backfill boundary");
  const ordered = [...eligible, ...rotating].sort((a, b) => a.login < b.login ? -1 : a.login > b.login ? 1 : 0);
  const queue = end ? ordered.filter(row => row.login <= end) : ordered;
  const byLogin = new Map(queue.map(row => [row.login, row]));
  const batch = [];
  const largestGroup = ordered.reduce((max, row) => Math.max(max, row.ids.length), 0);
  const priorityLimit = Math.min(limit - largestGroup, ids.length + Math.floor((limit - ids.length) * 2 / 3));
  for (const login of directory.priority ?? []) {
    const entry = byLogin.get(login);
    if (!entry || ids.length + entry.ids.length > priorityLimit) continue;
    if (!curated.has(login)) batch.push(entry);
    ids.push(...entry.ids);
    byLogin.delete(login);
  }
  const priorityIDs = new Set(ids);
  const start = backfill ? 0 : Math.max(0, queue.findIndex(entry => entry.login > (previous.through ?? "")));
  let through = "";
  for (const entry of queue.slice(start)) {
    if (!byLogin.has(entry.login)) continue;
    if (ids.length + entry.ids.length > limit) break;
    ids.push(...entry.ids);
    if (curated.has(entry.login)) priorityIDs.add(entry.ids[0]);
    else batch.push(entry);
    byLogin.delete(entry.login);
    through = entry.login;
  }
  const profiles = await batched(request, "channels", "snippet", batch.flatMap(entry => entry.ids));
  const uploads = new Map();
  const pending = ids.values();
  async function loadUploads() {
    for (const id of pending) {
      const items = await request("playlistItems", {
        part: "contentDetails", maxResults: String(videosPerChannel), playlistId: `UU${id.slice(2)}`,
      });
      uploads.set(id, items.map(item => item.contentDetails?.videoId).filter(Boolean));
      if (backfill && uploads.size % 500 === 0) console.log(`Checked ${uploads.size}/${ids.length} playlists`);
    }
  }
  await Promise.all(Array.from({ length: backfill ? 5 : 1 }, loadUploads));
  if (backfill) console.log(`Checked ${queue.length - byLogin.size} of ${queue.length} eligible creators, ${uploads.size} playlists including curated channels`);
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

  // Only report fresh live observations, never persisted live flags.
  const streams = {};
  const map = Object.fromEntries([...curated, ...Array.from(confirmed, ([login, entry]) => [login, entry.id])]);
  for (const id of Object.values(map)) {
    if (!priorityIDs.has(id)) continue;
    const video = videos(id).find(video => isLive(video, now));
    if (!video) continue;
    const count = video.liveStreamingDetails?.concurrentViewers;
    streams[id] = { live: true, viewers: count == null ? null : Number(count),
      videoId: video.id, title: video.snippet.title ?? null };
  }
  return {
    snapshot: { generatedAt: new Date(now).toISOString(), streams },
    aliases: { map },
    state: { through, confirmed: Object.fromEntries(confirmed) },
    requests,
  };
}

export function kickAliases(seed, directory, state) {
  const map = new Map(Object.entries(seed));
  const reserved = new Set(map.values());
  for (const [login, slug] of Object.entries(directory.direct ?? {})) {
    if (!map.has(login) && !reserved.has(slug)) {
      map.set(login, slug);
      reserved.add(slug);
    }
  }
  for (const { login, kick } of directory.youtube) {
    if (kick && state.confirmed[login]?.kick === kick && !map.has(login) && !reserved.has(kick)) {
      map.set(login, kick);
      reserved.add(kick);
    }
  }
  return Object.fromEntries(map);
}

async function main() {
  if (!process.env.YOUTUBE_API_KEY) throw new Error("YOUTUBE_API_KEY missing; retaining published data");
  const read = async path => JSON.parse(await readFile(path, "utf8"));
  const catalog = await read("tools/youtube-live/channels.json");
  const weekly = process.env.CREATOR_DIRECTORY_INPUT
    ? await read(process.env.CREATOR_DIRECTORY_INPUT) : { youtube: [] };
  const previous = process.env.DISCOVERY_INPUT ? await read(process.env.DISCOVERY_INPUT) : {};
  const seed = await read("tools/creator-directory/verified-seed.json");
  if (!previous.popular) {
    previous.confirmed = { ...seed, ...previous.confirmed };
  }
  if (process.env.CREATOR_DIRECTORY_INPUT && !weekly.youtube.length) throw new Error("Empty creator directory");
  const now = Date.now();
  const profiles = await read("tools/creator-directory/profile-seed.json");
  const popular = await collect(withProfileSeed(previous.popular, profiles), now);
  const directory = prioritize(weekly, popular, seed, catalog.channels);
  const backfill = process.env.CREATOR_BACKFILL === "true";
  const { snapshot, aliases, state, requests } = await generate(catalog, directory, previous, now, api, backfill,
    process.env.BACKFILL_THROUGH);
  state.popular = popular;
  console.log(`${popular.profiles.length} recent Twitch profiles, ${directory.priority.length} ranked candidates`);
  const kickSeed = await read("Strozz/Resources/KickAliases.json");
  const kick = kickAliases(kickSeed.map, directory, state);
  await writeFile(process.env.KICK_ALIASES_OUTPUT ?? "kick-aliases.json",
    JSON.stringify({ version: 1, generatedAt: snapshot.generatedAt, source: "creator-directory", map: kick }));
  await writeFile(process.env.YOUTUBE_LIVE_OUTPUT ?? "youtube-live.json", JSON.stringify(snapshot));
  await writeFile(process.env.TWITCH_YOUTUBE_ALIASES_OUTPUT ?? "twitch-youtube-aliases.json", JSON.stringify(aliases));
  await writeFile(process.env.DISCOVERY_OUTPUT ?? "youtube-discovery.json", JSON.stringify(state));
  console.log(`${Object.keys(aliases.map).length} YouTube links, ${Object.keys(kick).length} Kick links, ${Object.keys(snapshot.streams).length} live in snapshot, ${requests} API calls.`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
