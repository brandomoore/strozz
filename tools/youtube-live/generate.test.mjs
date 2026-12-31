import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { generate, kickAliases } from "./generate.mjs";

const now = Date.parse("2026-12-01T12:00:00Z");
const date = ms => new Date(now - ms).toISOString();
const channel = n => `UC${String(n).padStart(22, "0")}`;
const curated = { channels: [{ twitchLogin: "manual", youtubeChannelId: channel(0) }] };
const candidate = (login, n, kick = null) => ({ login, ids: [channel(n)], kick });

test("shipped creator links have unique owners and leave room for discovery", async () => {
  const read = async path => JSON.parse(await readFile(new URL(path, import.meta.url), "utf8"));
  const catalog = await read("./channels.json");
  const verified = await read("../creator-directory/verified-seed.json");
  const kick = await read("../../Strozz/Resources/KickAliases.json");
  const owners = new Map();
  function claim(login, id) {
    assert.match(login, /^[a-z0-9_]{1,25}$/);
    assert.match(id, /^UC[\w-]{22}$/);
    assert.ok(!owners.has(id), `${id} claimed by ${owners.get(id)} and ${login}`);
    owners.set(id, login);
  }
  const handles = new Map();
  for (const row of catalog.channels) {
    if (row.youtubeChannelId) {
      claim(row.twitchLogin, row.youtubeChannelId);
    } else {
      const handle = row.youtubeHandle.replace(/^@/, "").toLowerCase();
      assert.ok(handle && !handles.has(handle));
      handles.set(handle, channel(1000 + handles.size));
      claim(row.twitchLogin, handles.get(handle));
    }
  }
  for (const [login, entry] of Object.entries(verified)) claim(login, entry.id);
  assert.equal(new Set(owners.values()).size, owners.size);
  assert.equal(new Set(Object.values(kick.map)).size, Object.keys(kick.map).length);
  for (const [login, slug] of Object.entries(kick.map)) {
    assert.match(login, /^[a-z0-9_]{1,25}$/);
    assert.match(slug, /^[a-z0-9][a-z0-9_-]{0,99}$/);
  }
  const youtube = [candidate("ranked", 1), candidate("rotation", 2)];
  const load = mockAPI([live(1, "twitch.tv/ranked"), live(2, "twitch.tv/rotation")]);
  const result = await generate(catalog, { youtube, priority: ["ranked"] }, {}, now,
    (path, params) => params.forHandle ? [{ id: handles.get(params.forHandle.toLowerCase()) }] : load(path, params));
  assert.equal(result.aliases.map.ranked, channel(1));
  assert.equal(result.aliases.map.rotation, channel(2));
  assert.ok(result.requests <= 160);
});

function mockAPI(videos, profiles = {}) {
  return async (path, params) => {
    if (path === "playlistItems") {
      const owner = `UC${params.playlistId.slice(2)}`;
      return videos.filter(v => v.playlist === owner).map(v => ({ contentDetails: { videoId: v.id } }));
    }
    const ids = params.id.split(",");
    if (path === "channels") return ids.map(id => ({ id, snippet: { description: profiles[id] } }));
    assert.equal(path, "videos");
    return videos.filter(v => ids.includes(v.id));
  };
}

function live(n, description = "") {
  return { playlist: channel(n), id: `video${n}`,
    snippet: { channelId: channel(n), liveBroadcastContent: "live", description },
    liveStreamingDetails: { actualStartTime: date(5000), concurrentViewers: "123" } };
}

test("a directory row needs a creator cross-link and a broadcast owned by the channel", async () => {
  const youtube = [
    candidate("creator", 1, "other-name"), candidate("other", 2, "other"), candidate("unlinked", 3),
    candidate("wrong", 4), candidate("conflict", 5), candidate("manual", 6), candidate("duplicate", 0),
  ];
  const wrong = live(4, "https://twitch.tv/wrong");
  wrong.snippet.channelId = channel(1);
  const load = mockAPI([live(0), live(1), live(2, "Watch https://twitch.tv/Other/ https://kick.com.evil.test/other"),
    live(3, "https://not-twitch.tv/unlinked"), wrong, live(5, "https://twitch.tv/conflict https://twitch.tv/other"),
    live(6, "https://twitch.tv/manual")], { [channel(1)]: "www.twitch.tv/Creator\nhttps://kick.com/other-name" });
  const previous = { confirmed: { conflict: { id: channel(5), at: now - 1000 } } };
  const { aliases, snapshot, state } = await generate(curated, { youtube }, previous, now, load);
  assert.deepEqual(aliases.map, { manual: channel(0), creator: channel(1), other: channel(2) });
  assert.deepEqual(snapshot.streams, { [channel(0)]: { live: true, viewers: 123, videoId: "video0", title: null } });
  assert.deepEqual(kickAliases({}, { youtube }, state), { creator: "other-name" });
  assert.deepEqual(kickAliases({ seeded: "other-name" }, { youtube }, state), { seeded: "other-name" });
  assert.deepEqual(kickAliases({ creator: "saved" }, { youtube }, state), { creator: "saved" });
});

test("subscription links identify a Twitch owner but unrelated subdomains do not", async () => {
  const youtube = [candidate("creator", 1), candidate("other", 2)];
  const { aliases } = await generate(curated, { youtube }, {}, now, mockAPI([
    live(1, "Subscribe: https://subs.twitch.tv/Creator"),
    live(2, "https://unrelated.twitch.tv/other"),
  ]));
  assert.deepEqual(aliases.map, { manual: channel(0), creator: channel(1) });
});

test("recent ended streams establish identity, not live status; ambiguous or expired links disappear", async () => {
  const youtube = [{ login: "dual", ids: [channel(1), channel(2)] },
    candidate("expired", 3), candidate("recent", 4), candidate("future", 5)];
  const previous = { confirmed: { dual: { id: channel(1), at: now }, expired: { id: channel(3), at: now - 31 * 86400_000 } } };
  const ended = [live(0), live(4, "https://twitch.tv/recent")];
  for (const item of ended) item.liveStreamingDetails.actualEndTime = date(1000);
  const future = live(5, "https://twitch.tv/future");
  future.liveStreamingDetails.actualStartTime = date(-5000);
  const { aliases, snapshot, state } = await generate(curated, { youtube }, previous, now,
    mockAPI([...ended, live(1, "https://twitch.tv/dual"), live(2, "https://twitch.tv/dual"), future]));
  assert.deepEqual(aliases.map, { manual: channel(0), recent: channel(4) });
  assert.deepEqual(snapshot.streams, {});
  assert.equal(state.confirmed.recent.at, now - 1000);
});

test("rotation wraps, keeps whole creators together and budgets curated handle resolution", async () => {
  const catalog = { channels: Array.from({ length: 40 }, (_, i) => ({ twitchLogin: `seed${i}`, youtubeHandle: `@${i}` })) };
  const youtube = Array.from({ length: 160 }, (_, i) => ({
    login: `user${1000 + i}`, ids: [channel(1000 + i), channel(2000 + i)],
  }));
  let state = {};
  const visited = new Set();
  for (let iteration = 0; iteration < 6; iteration++) {
    const batch = new Set();
    let calls = 0;
    const result = await generate(catalog, { youtube }, state, now, async (path, params) => {
      calls++;
      if (params.forHandle) return [{ id: channel(params.forHandle) }];
      if (path !== "playlistItems") return [];
      batch.add(`UC${params.playlistId.slice(2)}`);
      return Array.from({ length: 5 }, (_, i) => ({ contentDetails: { videoId: `${params.playlistId}-${i}` } }));
    });
    assert.ok(calls <= 160);
    assert.equal(calls, result.requests);
    assert.ok(batch.has(channel(0)));
    for (const { ids, login } of youtube) {
      assert.equal(batch.has(ids[0]), batch.has(ids[1]));
      if (batch.has(ids[0])) visited.add(login);
    }
    if (result.state.through < state.through) break;
    state = result.state;
  }
  assert.equal(visited.size, youtube.length);
});

test("popular creators jump the cursor without starving rotation or promoting an unverified channel", async () => {
  const youtube = Array.from({ length: 200 }, (_, i) => candidate(`user${1000 + i}`, i + 1));
  const priority = youtube.map(row => row.login).reverse();
  const directory = { youtube, priority, direct: { popular: "other-name" } };
  const load = mockAPI([live(200, "https://twitch.tv/user1199"), live(199)]);
  const first = await generate(curated, directory, {}, now, load);
  assert.equal(first.aliases.map.user1199, channel(200));
  assert.equal(first.aliases.map.user1198, undefined);
  assert.equal(first.snapshot.streams[channel(200)].viewers, 123);
  assert.deepEqual(kickAliases({}, directory, first.state), { popular: "other-name" });
  const second = await generate(curated, directory, first.state, now, load);
  assert.ok(second.state.through > first.state.through);
  assert.ok(second.requests <= 160);
});

test("rotating curated links stay reserved and published even between live checks", async () => {
  const catalog = { channels: [...curated.channels,
    { twitchLogin: "zulu", youtubeChannelId: channel(200), rotate: true }] };
  const youtube = Array.from({ length: 119 }, (_, i) => candidate(`a${1000 + i}`, i + 1));
  youtube.push(candidate("impostor", 200), candidate("zulu", 201));
  const load = mockAPI([live(200), live(201, "twitch.tv/zulu")]);
  const first = await generate(catalog, { youtube }, {}, now, load);
  assert.equal(first.aliases.map.zulu, channel(200));
  assert.equal(first.snapshot.streams[channel(200)], undefined);
  const next = await generate(catalog, { youtube }, first.state, now, load);
  assert.equal(next.snapshot.streams[channel(200)].videoId, "video200");
  assert.equal(next.state.confirmed.zulu, undefined);
  const ranked = await generate(catalog, { youtube, priority: ["zulu"] }, {}, now, load);
  assert.equal(ranked.snapshot.streams[channel(200)].videoId, "video200");
  assert.equal(ranked.aliases.map.impostor, undefined);
});

test("manual backfill covers the full directory once and carries verified links into normal rotation", async () => {
  const youtube = Array.from({ length: 3900 }, (_, i) => candidate(`user${10000 + i}`, i + 1));
  const directory = { youtube, priority: ["user10000", "user10002"] };
  const load = mockAPI([live(3900, "https://twitch.tv/user13899")]);
  const seen = new Set();
  const result = await generate(curated, directory, { through: "user10500" }, now, async (path, params) => {
    if (path === "playlistItems") {
      assert.equal(params.maxResults, "10");
      assert.ok(!seen.has(params.playlistId));
      seen.add(params.playlistId);
    }
    return load(path, params);
  }, true);
  assert.equal(seen.size, 3901);
  assert.ok(result.requests <= 5500);
  assert.equal(result.aliases.map.user13899, channel(3900));
  const next = await generate(curated, directory, result.state, now + 1000, load);
  assert.equal(next.aliases.map.user13899, channel(3900));
  assert.ok(next.requests <= 160);
  const partial = await generate(curated, directory, result.state, now, load, true, "user10001");
  assert.equal(partial.state.through, "user10001");
  assert.equal(partial.aliases.map.user13899, channel(3900));
});

test("catalog failures do not become successful empty downloads", async () => {
  await assert.rejects(generate({ channels: [] }, { youtube: [] }, {}, now), /Empty/);
  await assert.rejects(generate(curated, { youtube: [] }, { confirmed: { user: {} } }, now), /Missing/);
  await assert.rejects(generate(curated, { youtube: [] }, {}, now, async () => { throw new Error("offline"); }), /offline/);
});
