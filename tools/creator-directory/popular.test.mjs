import assert from "node:assert/strict";
import test from "node:test";
import { collect, prioritize, socials } from "./popular.mjs";

const id = n => `UC${String(n).padStart(22, "0")}`;
const now = Date.parse("2026-12-24T00:00:00Z");

test("audit candidates survive ranking churn without taking another creator's channel", () => {
  const directory = { youtube: [{ login: "owner", ids: [id(1)] }] };
  const popular = { profiles: [{ login: "other", youtube: [id(2)] }], handles: [] };
  const result = prioritize(directory, popular, {
    wrong: { id: id(1) }, conflict: { id: id(2) }, creator: { id: id(3) },
  });
  assert.deepEqual(result.youtube, [
    { login: "creator", ids: [id(3)], kick: null },
    { login: "owner", ids: [id(1)] },
  ]);
  assert.deepEqual(result.priority, []);
});

test("public profile URLs must be direct, unique and on the right provider", () => {
  assert.deepEqual(socials(["https://www.kick.com/Other-Name/", "https://youtube.com/@Creator/live",
    "https://kick.com.invalid/other", "https://kick.com/browse", "https://invalid@kick.com/fake"]),
    { kick: "other-name", youtube: ["@creator"] });
  assert.equal(socials(["https://kick.com/a", "https://kick.com/b"]).kick, null);
});

test("rankings prioritize candidates, not aliases; conflicting owners and name-only overlaps stay out", async () => {
  const popular = await collect({}, now, {
    twitch: async () => [
      { login: "zulu", youtube: ["@video"], viewers: 100 },
      { login: "same", youtube: [id(2)], viewers: 30 },
      { login: "one", youtube: [id(3)], kick: "shared" },
      { login: "two", youtube: [id(3)], kick: "shared" },
    ],
    kick: async () => ["zulu", "same", "other"],
    youtube: async () => [id(4)],
    resolveHandle: async () => id(1),
    kickYouTube: async slug => slug === "zulu" ? "@video" : "@unrelated",
  });
  const result = prioritize({ youtube: [{ login: "beta", ids: [id(4)] },
    { login: "alpha", kick: "other", ids: [id(5)] }] }, popular);
  assert.deepEqual(result.priority, ["zulu", "beta", "same", "alpha"]);
  assert.deepEqual({ ...result.direct }, { zulu: "zulu" });
  assert.deepEqual(result.youtube.map(row => row.login), ["alpha", "beta", "same", "zulu"]);
  const sparse = {
    twitch: async () => [{ login: "zulu", youtube: [] }],
    kick: async () => ["new"], youtube: async () => [id(6)],
  };
  const retry = await collect(popular, now + 86400_000, sparse);
  assert.equal(retry.profiles.find(row => row.login === "zulu").at, now);
  const later = await collect(retry, now + 31 * 86400_000, sparse);
  assert.equal(later.profiles.length, 0);
  assert.equal(later.handles.length, 0);
});
