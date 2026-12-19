import assert from "node:assert/strict";
import test from "node:test";
import { addIdentity, addWikidata, candidates, catalogs, profiles } from "./generate.mjs";

const id = "UCbJ-1yM55NHrR1GS9hhPuvg";
const item = { value: "http://www.wikidata.org/entity/Q1" };

test("join on item identity and reject malformed IDs or multiple owners", () => {
  const entries = new Map();
  addWikidata(entries, [id, id, "UCinvalid"].map(value => ({
    item, login: { value: "Creator" }, youtube: { value },
  })), "youtube");
  addWikidata(entries, [{ item, login: { value: "creator" }, kick: { value: "Other-Name" } }], "kick");
  const directory = candidates(entries);
  assert.deepEqual([...directory], [["creator", { ids: [id], kick: "other-name" }]]);
  assert.deepEqual(catalogs(directory, new Map([["creator", { youtube: [], kick: new Set() }]]), {}).kick, {});
  addIdentity(entries, "Q2", "youtube", id);
  assert.deepEqual(candidates(entries).get("creator").ids, []);
  addIdentity(entries, "Q2", "twitch", "creator");
  assert.equal(candidates(entries).size, 0);
});

test("bad or incomplete sources cannot replace the published directory", () => {
  assert.throws(() => addWikidata(new Map(), [{ item: { value: "bad" } }], "youtube"), /Invalid/);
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
