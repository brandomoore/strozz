// Weekly, server-side only. Wikidata's CC0 identifiers are candidates, not proof.
import { readFile, writeFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import { setTimeout as delay } from "node:timers/promises";

const agent = "StrozzCreatorDirectory/1.0 (https://github.com/brandomoore/strozz)";
const twitchLogin = /^[a-z0-9_]{1,25}$/;
const youtubeID = /^UC[A-Za-z0-9_-]{22}$/;
const kickSlug = /^[a-z0-9_-]{1,50}$/;

async function request(url, options) {
  const host = new URL(url).hostname;
  for (let attempt = 0; ; attempt++) {
    let response;
    try {
      response = await fetch(url, { signal: AbortSignal.timeout(120_000), ...options });
      if (!response.ok) {
        await response.body?.cancel();
        throw new Error(`${host}: HTTP ${response.status}`);
      }
      if (response.headers.get("content-type")?.includes("text/html")) throw new Error(`${host}: unexpected HTML`);
      const result = await response.json();
      if (result.errors?.length) {
        const message = String(result.errors[0].message).slice(0, 120);
        if (attempt < 2 && /temporar|timeout|service error|internal server|rate limit/i.test(message)) {
          console.warn(`${host}: ${message}; retrying profile batch`);
          await delay(5000 * (attempt + 1));
          continue;
        }
        throw new Error(`${host}: ${message}`);
      }
      return result;
    } catch (error) {
      const transient = !response || response.status === 429 || response.status >= 500
        || (response.ok && (error instanceof TypeError || error.name === "TimeoutError"));
      const wait = Number(response?.headers.get("retry-after")) || 2 ** (attempt + 1);
      if (!transient || attempt >= 2 || wait > 120) throw error;
      console.warn(`${host}: ${error.message}; retrying in ${wait}s`);
      await delay(wait * 1000);
    }
  }
}

export function addIdentity(entries, key, platform, value) {
  if (typeof value !== "string" || !key) return;
  if (platform !== "youtube") value = value.toLowerCase();
  if (!({ twitch: twitchLogin, youtube: youtubeID, kick: kickSlug })[platform].test(value)) return;
  if (!entries.has(key)) entries.set(key, { twitch: new Set(), youtube: new Set(), kick: new Set() });
  entries.get(key)[platform].add(value);
}

export function addWikidata(entries, rows, platform) {
  for (const row of rows) {
    const key = row.item.value.split("/").at(-1);
    if (!/^Q\d+$/.test(key)) throw new Error("Invalid Wikidata item");
    addIdentity(entries, key, "twitch", row.login.value);
    addIdentity(entries, key, platform, row[platform].value);
  }
}

async function directories() {
  const entries = new Map();
  for (const [platform, property] of [["youtube", "P2397"], ["kick", "P13863"]]) {
    const url = new URL("https://query.wikidata.org/sparql");
    url.searchParams.set("format", "json");
    url.searchParams.set("query", `SELECT ?item ?login ?${platform} WHERE { ?item wdt:${property} ?${platform} ; wdt:P5797 ?login . }`);
    const { results } = await request(url, { headers: { "User-Agent": agent } });
    if (!Array.isArray(results?.bindings) || !results.bindings.length) throw new Error(`Invalid ${platform} directory`);
    addWikidata(entries, results.bindings, platform);
  }
  return entries;
}

async function twitch(query, variables) {
  const result = await request("https://gql.twitch.tv/gql", {
    method: "POST",
    headers: { "Client-ID": "kimne78kx3ncx6brgo4mv6wki5h1ko", "Content-Type": "application/json" },
    body: JSON.stringify({ query, variables }),
  });
  return result.data;
}

export async function profiles(logins, query = twitch) {
  const result = new Map();
  for (let i = 0; i < logins.length; i += 100) {
    if (i > 0) await delay(1000);
    const batch = logins.slice(i, i + 100);
    const { users } = await query(`query Directory($logins: [String!]) {
      users(logins: $logins) { login channel { socialMedias { url } } }
    }`, { logins: batch });
    for (const user of users) {
      if (!user || !batch.includes(user.login)) continue;
      const links = { youtube: new Set(), kick: new Set() };
      for (const { url } of user.channel?.socialMedias ?? []) {
        if (!URL.canParse(url)) continue;
        const { protocol, hostname, username, password, pathname } = new URL(url);
        if (protocol !== "https:" || username || password) continue;
        const [first, second] = pathname.split("/").slice(1);
        if (/^(www\.)?kick\.com$/.test(hostname) && /^\/[\w-]+\/?$/.test(pathname)) {
          links.kick.add(first.toLowerCase());
        }
        if (/^((www|m)\.)?youtube\.com$/.test(hostname)) {
          if (first === "channel" && youtubeID.test(second)) links.youtube.add(second);
          if (/^@[\w.-]+$/.test(first)) links.youtube.add(first.toLowerCase());
        }
      }
      result.set(user.login, links);
    }
  }
  return result;
}

export function candidates(entries) {
  const owners = new Map();
  for (const [key, entry] of entries) {
    for (const platform of ["twitch", "youtube", "kick"]) {
      for (const value of entry[platform]) {
        const id = `${platform}:${value}`;
        owners.set(id, owners.has(id) ? null : key);
      }
    }
  }
  const result = new Map();
  for (const [key, entry] of entries) {
    if (entry.twitch.size !== 1) continue;
    const [login] = entry.twitch;
    if (owners.get(`twitch:${login}`) !== key) continue;
    const ids = [...entry.youtube].filter(id => owners.get(`youtube:${id}`) === key).sort();
    const [slug] = entry.kick;
    const kick = entry.kick.size === 1 && owners.get(`kick:${slug}`) === key ? slug : null;
    if (ids.length || kick) result.set(login, { ids, kick });
  }
  return result;
}

export function catalogs(directory, socials, seed) {
  const youtube = [];
  const kick = new Map(Object.entries(seed));
  const reserved = new Set(kick.values());
  for (const login of [...directory.keys()].sort()) {
    const links = socials.get(login);
    if (!links) continue;
    const { ids, kick: slug } = directory.get(login);
    if (ids.length) youtube.push({ login, ids, links: [...links.youtube].sort() });
    if (slug && !kick.has(login) && !reserved.has(slug) && links.kick.size === 1 && links.kick.has(slug)) {
      kick.set(login, slug);
    }
  }
  if (!youtube.length) throw new Error("Refusing to replace the directory with an empty result");
  return { youtube, kick: Object.fromEntries(kick) };
}

async function main() {
  const directory = candidates(await directories());
  const socials = await profiles([...directory.keys()]);
  const seed = JSON.parse(await readFile("Strozz/Resources/KickAliases.json", "utf8"));
  const { youtube, kick } = catalogs(directory, socials, seed.map);
  const generatedAt = new Date().toISOString();
  await writeFile(process.env.CREATOR_DIRECTORY_OUTPUT ?? "creator-directory.json",
    JSON.stringify({ generatedAt, youtube }));
  await writeFile(process.env.KICK_ALIASES_OUTPUT ?? "kick-aliases.json",
    JSON.stringify({ version: 1, generatedAt, source: "creator-directory", aliasCount: Object.keys(kick).length, map: kick }, null, 2));
  console.log(`${youtube.length} Twitch creators with YouTube candidates; ${Object.keys(kick).length} confirmed Kick links.`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
