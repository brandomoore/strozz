// Weekly, server-side only. Wikidata's CC0 identifiers are candidates, not proof.
import { writeFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import { setTimeout as delay } from "node:timers/promises";

const agent = "StrozzCreatorDirectory/1.0 (https://github.com/brandomoore/strozz)";
const twitchLogin = /^[a-z0-9_]{1,25}$/;
const youtubeID = /^UC[A-Za-z0-9_-]{22}$/;
const kickSlug = /^[a-z0-9_-]{1,50}$/;

async function request(url) {
  const host = new URL(url).hostname;
  for (let attempt = 0; ; attempt++) {
    let response;
    try {
      response = await fetch(url, { signal: AbortSignal.timeout(120_000), headers: { "User-Agent": agent } });
      if (!response.ok) {
        await response.body?.cancel();
        throw new Error(`${host}: HTTP ${response.status}`);
      }
      if (response.headers.get("content-type")?.includes("text/html")) throw new Error(`${host}: unexpected HTML`);
      return await response.json();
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
    const { results } = await request(url);
    if (!Array.isArray(results?.bindings) || !results.bindings.length) throw new Error(`Invalid ${platform} directory`);
    addWikidata(entries, results.bindings, platform);
  }
  return entries;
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
  const result = [];
  for (const [key, entry] of entries) {
    if (entry.twitch.size !== 1) continue;
    const [login] = entry.twitch;
    if (owners.get(`twitch:${login}`) !== key) continue;
    const ids = [...entry.youtube].filter(id => owners.get(`youtube:${id}`) === key).sort();
    const [slug] = entry.kick;
    const kick = entry.kick.size === 1 && owners.get(`kick:${slug}`) === key ? slug : null;
    if (ids.length) result.push({ login, ids, kick });
  }
  if (!result.length) throw new Error("Refusing to replace the directory with an empty result");
  return result.sort((a, b) => a.login < b.login ? -1 : 1);
}

async function main() {
  const youtube = candidates(await directories());
  const generatedAt = new Date().toISOString();
  await writeFile(process.env.CREATOR_DIRECTORY_OUTPUT ?? "creator-directory.json",
    JSON.stringify({ generatedAt, youtube }));
  console.log(`${youtube.length} Twitch creators with YouTube candidates; ${youtube.filter(row => row.kick).length} with Kick candidates.`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
