import assert from "node:assert/strict";
import test from "node:test";
import { gzipSync } from "node:zlib";
import { addIdentity, addWikidata, candidates, catalogs, profiles, readHandles } from "./generate.mjs";

const id = "UCbJ-1yM55NHrR1GS9hhPuvg";
const line = JSON.stringify({ qid: "Q1", handles: [
  { platform: "twitch", value: "Creator" },
  { platform: "youtube_channel", value: id },
  { platform: "youtube_channel", value: "UCinvalid" },
  { platform: "kick", value: "Other-Name" },
] });

test("raw and decoded snapshots join on Wikidata identity, not independent votes", async () => {
  for (const body of [line, gzipSync(line)]) {
    const entries = await readHandles(new Response(body, { headers: { "Content-Encoding": "gzip" } }));
    addWikidata(entries, [{ item: { value: "http://www.wikidata.org/entity/Q1" },
      login: { value: "creator" }, youtube: { value: id } }], "youtube");
    const directory = candidates(entries);
    assert.deepEqual([...directory], [["creator", { ids: [id], kick: "other-name" }]]);
    assert.deepEqual(catalogs(directory, new Map([["creator", { youtube: [], kick: new Set() }]]), {}).kick, {});
    addIdentity(entries, "Q2", "youtube", id);
    assert.deepEqual(candidates(entries).get("creator").ids, []);
    addIdentity(entries, "Q2", "twitch", "creator");
    assert.equal(candidates(entries).size, 0);
  }
});

test("bad or incomplete sources cannot replace the published directory", async () => {
  await assert.rejects(readHandles(new Response(gzipSync(line).subarray(0, -4))));
  await assert.rejects(readHandles(new Response("{}")), /No Twitch/);
  await assert.rejects(readHandles(new Response(line.replace("Q1", "bad"))), /identity/);
  assert.throws(() => catalogs(new Map(), new Map(), {}), /empty/);
});

test("profile checks require real hosts and unambiguous Kick links, respecting curated owners", async () => {
  const names = ["creator", "duplicate", "manual", "reserved"];
  const directory = new Map(names.map(login => [login, { ids: [id], kick: login }]));
  const socials = await profiles(names, async () => ({ users: names.map(login => ({
    login, channel: { socialMedias: [
      `https://kick.com/${login}`, "https://www.youtube.com/@Creator/live",
      "https://kick.com.evil.example/notme", "https://user@kick.com/other", "https://youtube.com.evil.example/@other",
      ...(login === "duplicate" ? ["https://kick.com/second"] : []),
    ].map(url => ({ url })) },
  })) }));
  const result = catalogs(directory, socials, { manual: "reserved" });
  assert.deepEqual(result.kick, { manual: "reserved", creator: "creator" });
  assert.deepEqual(result.youtube[0].links, ["@creator"]);
});
