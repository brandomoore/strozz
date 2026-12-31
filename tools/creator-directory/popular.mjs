import { readFile, writeFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

const channelID = /^UC[\w-]{22}$/;
const loginPattern = /^[a-z0-9_]{1,25}$/;
const slugPattern = /^[a-z0-9][a-z0-9_-]{0,99}$/;
const maxAge = 30 * 86400_000;

async function request(url, options) {
  const response = await fetch(url, { signal: AbortSignal.timeout(15_000), ...options });
  if (!response.ok) throw new Error(`${new URL(url).host}: HTTP ${response.status}`);
  return response;
}

export function socials(urls) {
  const kick = new Set(), youtube = new Set();
  for (const raw of urls) {
    if (!URL.canParse(raw)) continue;
    const url = new URL(raw);
    if (!["http:", "https:"].includes(url.protocol) || url.username || url.password || url.port) continue;
    const host = url.hostname.replace(/^www\./, "");
    const [first, second] = url.pathname.split("/").filter(Boolean);
    if (host === "kick.com" && first && !second && slugPattern.test(first.toLowerCase())
      && !/^(browse|categories|search|settings|api|videos?|clips)$/i.test(first)) kick.add(first.toLowerCase());
    if (host !== "youtube.com" && host !== "m.youtube.com") continue;
    if (first === "channel" && channelID.test(second)) youtube.add(second);
    if (/^@[\w.-]+$/.test(first)) youtube.add(first.toLowerCase());
  }
  return { kick: kick.size === 1 ? [...kick][0] : null, youtube: [...youtube].sort() };
}

async function twitchQuery(query, variables = {}) {
  const response = await request("https://gql.twitch.tv/gql", {
    method: "POST", headers: { "Client-ID": "kimne78kx3ncx6brgo4mv6wki5h1ko", "Content-Type": "application/json" },
    body: JSON.stringify({ query, variables }),
  });
  return (await response.json()).data;
}

async function twitch(wide = false) {
  const fields = "edges { node { viewersCount broadcaster { login channel { socialMedias { url } } } } }";
  const query = `{
    streams(first:30, options:{sort:VIEWER_COUNT}) { ${fields} }
    english: streams(first:30, options:{sort:VIEWER_COUNT,broadcasterLanguages:[EN]}) { ${fields} }
    games(first:${wide ? 30 : 12}, options:{sort:VIEWER_COUNT}) { edges { node {
      streams(first:${wide ? 30 : 15}, sort:VIEWER_COUNT) { ${fields} }
    } } }
  }`;
  const data = await twitchQuery(query);
  const rows = new Map();
  for (const list of [data?.streams, data?.english, ...(data?.games?.edges ?? []).map(e => e.node?.streams)]) {
    for (const { node } of list?.edges ?? []) {
      const login = node?.broadcaster?.login?.toLowerCase();
      if (!login || !loginPattern.test(login) || rows.has(login)) continue;
      const urls = (node.broadcaster.channel?.socialMedias ?? []).map(link => link?.url);
      rows.set(login, { login, viewers: node.viewersCount ?? 0, ...socials(urls) });
    }
  }
  if (rows.size && ![...rows.values()].some(row => row.kick || row.youtube.length)) {
    const logins = [...rows.keys()];
    const query = `query Profiles($logins:[String!]!) {
      users(logins:$logins) { login channel { socialMedias { url } } }
    }`;
    for (let i = 0; i < logins.length; i += 30) {
      try {
        const profiles = await twitchQuery(query, { logins: logins.slice(i, i + 30) });
        for (const user of profiles?.users ?? []) {
          const row = rows.get(user?.login?.toLowerCase());
          if (row) Object.assign(row, socials((user.channel?.socialMedias ?? []).map(link => link?.url)));
        }
      } catch (error) {
        console.warn(`Skipping Twitch profile batch: ${error.message}`);
      }
    }
  }
  return [...rows.values()].sort((a, b) => b.viewers - a.viewers);
}

async function kick() {
  const { data } = await (await request("https://web.kick.com/api/v1/livestreams?limit=100&sort=viewer_count_desc")).json();
  return data.livestreams.map(row => row.channel.slug.toLowerCase()).filter(slug => slugPattern.test(slug));
}

async function kickYouTube(slug) {
  const profile = await (await request(`https://kick.com/api/v1/channels/${slug}`)).json();
  if (profile.slug?.toLowerCase() !== slug) return null;
  const raw = profile.user?.youtube?.trim();
  if (!raw) return null;
  if (channelID.test(raw)) return raw;
  if (/^@?[\w.-]+$/.test(raw)) return `@${raw.replace(/^@/, "").toLowerCase()}`;
  return socials([raw]).youtube[0];
}

async function youtube() {
  const html = await (await request("https://www.youtube.com/live?hl=en&gl=US")).text();
  const ids = new Set();
  JSON.parse(html.match(/var ytInitialData = (.+?);<\/script>/)?.[1], (key, value) => {
    if (key === "videoRenderer") {
      const id = value.ownerText?.runs?.[0]?.navigationEndpoint?.browseEndpoint?.browseId;
      if (channelID.test(id)) ids.add(id);
    }
    return value;
  });
  return [...ids];
}

async function resolveHandle(handle) {
  const html = await (await request(`https://www.youtube.com/${handle}`)).text();
  return html.match(/<link rel="canonical" href="https:\/\/www\.youtube\.com\/channel\/(UC[\w-]{22})"/)?.[1];
}

export function withProfileSeed(previous, seed) {
  if (!previous) return seed;
  const profiles = new Map((previous.profiles ?? []).map(row => [row.login, row]));
  for (const row of seed.profiles) {
    if (!profiles.has(row.login) || profiles.get(row.login).at < row.at) profiles.set(row.login, row);
  }
  return { ...previous, profiles: [...profiles.values()] };
}

export async function collect(previous, now, sources = { twitch, kick, youtube, resolveHandle, kickYouTube }, wide = false) {
  const result = {};
  await Promise.all(["twitch", "kick", "youtube"].map(async name => {
    try {
      const rows = await sources[name](wide);
      if (!rows.length) throw new Error("empty ranking");
      result[name] = { at: now, rows };
    } catch (error) {
      console.warn(`Skipping ${name} ranking: ${error.message}`);
      if (previous[name]?.at > now - 86400_000) result[name] = previous[name];
    }
  }));
  const profiles = new Map((previous.profiles ?? []).filter(row => row.at > now - maxAge).map(row => [row.login, row]));
  const handles = new Map((previous.handles ?? []).filter(row => row.at > now - 7 * 86400_000).map(row => [row.handle, row]));
  if (result.twitch?.at === now) {
    const linked = result.twitch.rows.filter(row => row.kick || row.youtube.length);
    if (!linked.length) console.warn("Twitch returned rankings without profile links; keeping prior evidence");
    for (const row of linked) profiles.set(row.login, { ...row, at: now });
  }
  for (const slug of (result.kick?.rows ?? []).filter(slug => {
    const profile = profiles.get(slug);
    return profile && !profile.kick && profile.youtube.length === 1;
  }).slice(0, 8)) {
    const profile = profiles.get(slug);
    try {
      if (await sources.kickYouTube(slug) === profile.youtube[0]) profile.kick = slug;
    } catch (error) {
      console.warn(`Skipping Kick profile: ${error.message}`);
    }
  }
  const pending = [...new Set([...profiles.values()].sort((a, b) => b.viewers - a.viewers)
    .flatMap(row => row.youtube).filter(id => id.startsWith("@") && !handles.has(id)))].slice(0, wide ? 350 : 24);
  let failures = 0;
  async function worker() {
    while (pending.length) {
      const handle = pending.shift();
      try {
        const id = await sources.resolveHandle(handle);
        if (channelID.test(id)) handles.set(handle, { handle, id, at: now });
        else failures++;
      } catch { failures++; }
    }
  }
  await Promise.all([worker(), worker(), worker()]);
  if (failures) console.warn(`${failures} YouTube handles unresolved`);
  return { ...result, profiles: [...profiles.values()], handles: [...handles.values()] };
}

// A ranking selects what to check, not whose chat to attach.
export function prioritize(directory, popular, verifiedSeed = {}, curated = []) {
  const handles = new Map(popular.handles.map(row => [row.handle, row.id]));
  const rows = new Map(directory.youtube.map(row => [row.login, { ...row, ids: [...row.ids] }]));
  const owners = new Map();
  for (const row of rows.values()) for (const id of row.ids) owners.set(id, row.login);
  const claims = new Map();
  // A previous audit supplies candidates for rechecking, not a new verification date.
  const audited = Object.entries(verifiedSeed).map(([login, entry]) => ({ login, youtube: [entry.id] }));
  for (const profile of [...popular.profiles, ...audited]) {
    for (const target of profile.youtube) {
      const id = handles.get(target) ?? target;
      if (!channelID.test(id) || owners.has(id)) continue;
      if (!claims.has(id)) claims.set(id, new Set());
      claims.get(id).add(profile.login);
    }
  }
  for (const [id, logins] of claims) {
    if (logins.size !== 1) continue;
    const [login] = logins;
    if (!rows.has(login)) rows.set(login, { login, ids: [], kick: null });
    rows.get(login).ids.push(id);
    owners.set(id, login);
  }
  const kickOwners = new Map();
  for (const row of [...rows.values(), ...popular.profiles]) {
    if (!row.kick) continue;
    if (!kickOwners.has(row.kick)) kickOwners.set(row.kick, new Set());
    kickOwners.get(row.kick).add(row.login);
  }
  const direct = Object.create(null);
  for (const { login, kick } of popular.profiles) {
    if (kick && kickOwners.get(kick).size === 1 && (!rows.get(login)?.kick || rows.get(login).kick === kick)) {
      direct[login] = kick;
    }
  }
  const priority = new Set();
  const rotating = new Map(curated.filter(row => row.rotate).map(row => [row.youtubeChannelId, row.twitchLogin]));
  const rankedLogins = new Set([...rows.keys(), ...rotating.values()]);
  const lists = [popular.twitch?.rows.map(row => row.login) ?? [],
    popular.kick?.rows.map(slug => kickOwners.get(slug)?.values().next().value ?? slug) ?? [],
    popular.youtube?.rows.map(id => rotating.get(id) ?? owners.get(id)) ?? []];
  for (let i = 0; i < Math.max(...lists.map(list => list.length)); i++) {
    for (const list of lists) if (rankedLogins.has(list[i])) priority.add(list[i]);
  }
  return { youtube: [...rows.values()].sort((a, b) => a.login < b.login ? -1 : 1), priority: [...priority], direct };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const directory = JSON.parse(await readFile(process.env.CREATOR_DIRECTORY_INPUT, "utf8"));
  const seed = JSON.parse(await readFile(new URL("./profile-seed.json", import.meta.url), "utf8"));
  const popular = await collect(seed, Date.now(), undefined, process.argv.includes("--wide"));
  const { priority, direct, youtube } = prioritize(directory, popular);
  if (!popular.profiles.length) throw new Error("No published profiles to seed");
  const profiles = popular.profiles.map(({ login, kick, youtube, at }) => ({ login, kick, youtube, at }));
  const lines = rows => rows.map(row => `    ${JSON.stringify(row)}`).join(",\n");
  await writeFile(process.env.POPULAR_OUTPUT,
    `{\n  "profiles": [\n${lines(profiles)}\n  ],\n  "handles": [\n${lines(popular.handles)}\n  ]\n}\n`);
  console.log(`Twitch ${popular.twitch?.rows.length}, Kick ${popular.kick?.rows.length}, YouTube ${popular.youtube?.rows.length}, ${youtube.length} candidates, ${priority.length} prioritized, ${Object.keys(direct).length} direct Kick links`);
}
