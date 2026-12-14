// Checks app/links/worker.mjs, in process, or the deployed Worker when
// SPLITZ_LINKS_ORIGIN is set:
//
//     node --test app/links/test.mjs
//     SPLITZ_LINKS_ORIGIN=https://splitz.fyi node --test app/links/test.mjs
//
// The association must name exactly the iOS app and the return path, and be
// served with no redirect; everything else is refused.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";
import worker, { APP_ID } from "./worker.mjs";

const here = new URL(".", import.meta.url);
const origin = process.env.SPLITZ_LINKS_ORIGIN;

async function ask(method, path) {
  if (origin) return fetch(new URL(path, origin), { method, redirect: "manual" });
  return worker.fetch(new Request(new URL(path, "https://splitz.fyi"), { method }));
}

const aasa = "/.well-known/apple-app-site-association";

test("the app ID is the iOS project's team and bundle id", () => {
  const pbx = readFileSync(new URL("../ios/Runner.xcodeproj/project.pbxproj", here), "utf8");
  const teams = new Set([...pbx.matchAll(/DEVELOPMENT_TEAM = (\w+);/g)].map((m) => m[1]));
  const bundles = new Set([...pbx.matchAll(/PRODUCT_BUNDLE_IDENTIFIER = ([\w.]+);/g)].map((m) => m[1]));
  assert.deepEqual([...teams], [APP_ID.split(".")[0]], "one team, the association's");
  assert.ok(bundles.has(APP_ID.slice(APP_ID.indexOf(".") + 1)), "the app's bundle id");
});

test("GET serves the association for the one app and the return path", async () => {
  const r = await ask("GET", aasa);
  assert.equal(r.status, 200);
  assert.match(r.headers.get("content-type") ?? "", /^application\/json/);
  const body = await r.json();
  assert.deepEqual(body.applinks.details.map((d) => d.appIDs), [[APP_ID]]);
  assert.deepEqual(body.applinks.details[0].components.map((c) => c["/"]), ["/zeconnect/return"]);
  // No fragment or query pattern: the default `*` lets every return and wake text through.
  assert.ok(body.applinks.details[0].components.every((c) => !("#" in c) && !("?" in c) && !c.exclude));
});

test("HEAD answers too", async () => {
  assert.equal((await ask("HEAD", aasa)).status, 200);
});

test("any other method on the association is 405", async () => {
  for (const m of ["POST", "PUT", "DELETE"]) assert.equal((await ask(m, aasa)).status, 405, m);
});

test("every other path is 404, the return path included", async () => {
  for (const path of ["/", "/zeconnect/return", `${aasa}.json`, `${aasa}/`, "/apple-app-site-association", "/.well-known/"]) {
    assert.equal((await ask("GET", path)).status, 404, path);
  }
});
