import assert from "node:assert/strict";
import test from "node:test";
import { addIdentity, addWikidata, candidates } from "./generate.mjs";

const id = "UCbJ-1yM55NHrR1GS9hhPuvg";
const item = { value: "http://www.wikidata.org/entity/Q1" };

test("join accounts on item identity and discard malformed or ambiguous identifiers", () => {
  const entries = new Map();
  addWikidata(entries, [id, id, "UCinvalid"].map(value => ({
    item, login: { value: "Creator" }, youtube: { value },
  })), "youtube");
  addWikidata(entries, [{ item, login: { value: "creator" }, kick: { value: "Other-Name" } }], "kick");
  assert.deepEqual(candidates(entries), [{ login: "creator", ids: [id], kick: "other-name" }]);
  addIdentity(entries, "Q2", "kick", "other-name");
  assert.equal(candidates(entries)[0].kick, null);
  addIdentity(entries, "Q2", "youtube", id);
  assert.throws(() => candidates(entries), /empty/);
});

test("a shared Twitch account or malformed item cannot establish an identity", () => {
  const entries = new Map();
  addIdentity(entries, "Q1", "twitch", "creator");
  addIdentity(entries, "Q1", "youtube", id);
  addIdentity(entries, "Q2", "twitch", "creator");
  assert.throws(() => candidates(entries), /empty/);
  assert.throws(() => addWikidata(entries, [{ item: { value: "bad" } }], "youtube"), /Invalid/);
});
