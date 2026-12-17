// The Relay class's store over node:sqlite: a store written by an earlier
// index.js read and pushed to by this one, a new channel, pushes racing on a
// channel being indexed, an older writer growing a channel mid-push, and
// expiry. The ctx.storage.sql surface given to it is the one index.js calls
// (exec -> toArray / one / iteration, transactionSync), not Cloudflare's
// runtime, which the rest of test.sh runs.
//   node store.mjs <earlier index.js> <this index.js>
import { DatabaseSync } from "node:sqlite";
import { readFileSync, writeFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [oldSrc, newSrc] = process.argv.slice(2);
const dir = mkdtempSync(join(tmpdir(), "relay-harness-"));
const load = async (src, tag) => {
  const text = readFileSync(src, "utf8").replace(
    'import { DurableObject } from "cloudflare:workers";',
    "class DurableObject { constructor(ctx, env) { this.ctx = ctx; this.env = env; } }",
  );
  const path = join(dir, `${tag}.mjs`);
  writeFileSync(path, text);
  return await import(path);
};

const ctxOver = (db) => ({
  storage: {
    sql: {
      exec(query, ...args) {
        const rows = db.prepare(query).all(...args);
        return {
          toArray: () => rows,
          one: () => {
            if (rows.length !== 1) throw new Error(`one(): ${rows.length} rows for ${query}`);
            return rows[0];
          },
          [Symbol.iterator]: () => rows[Symbol.iterator](),
        };
      },
    },
    transactionSync(fn) {
      db.exec("BEGIN");
      try {
        const r = fn();
        db.exec("COMMIT");
        return r;
      } catch (e) {
        db.exec("ROLLBACK");
        throw e;
      }
    },
  },
});

// Segments of 150 characters hold two of the shortest blobs a relay takes.
// ROW_CHARS 0: held is counted in characters alone here; the rows a blob
// adds are checked on stores of their own, at the end.
const env = { LEGACY_UNSTAMPED: "1", SEGMENT_CHARS: "150", EXPIRE_DAYS: "1", ROW_CHARS: "0" };
// `name` as a blob a relay takes: padded to the shortest, 55 characters.
const b = (name) => name.padEnd(55, "_");
const body = (x) => new Response(JSON.stringify(x)).body;
let failures = 0;
const check = (what, got, want) => {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  if (!ok) failures++;
  console.log(`${ok ? "ok  " : "FAIL"} ${what}${ok ? "" : `: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`}`);
};

const OldRelay = (await load(oldSrc, "old")).Relay;
const { Relay: NewRelay, workBits } = await load(newSrc, "new");

// work bits: the figures splitz_host relay_work_test.dart, splitz-host and
// tools/relay/server.py pin
check("work: by characters", [0, 1, 1024, 1025, 2048, 2049, 65536, 65537].map((c) => workBits(c, 1, 16)), [16, 16, 16, 17, 17, 18, 22, 23]);
check("work: a blob is a unit however short", [[0, 0], [55, 1], [110, 2], [165, 3], [220, 4], [275, 5]].map(([c, n]) => workBits(c, n, 16)), [16, 16, 17, 18, 18, 19]);
check("work: characters past the blobs' units", [workBits(2049, 1, 16), workBits(2840, 2, 16), workBits(1, 1, 20)], [18, 18, 20]);
const db = new DatabaseSync(join(dir, "store.db"));
const C = "c".repeat(64);
const D = "d".repeat(64);
const E = "e".repeat(64);
const now = Date.UTC(2026, 11, 11);

const push = async (relay, ch, blobs, at = now) => {
  const r = await relay.handle("POST", ch, body({ blobs }), "192.0.2.1", at);
  return r.status;
};
const get = async (relay, ch, at = now, from = null) =>
  (await (await relay.handle("GET", ch, null, "", at, from)).json()).blobs;
const rows = (q, ...a) => db.prepare(q).all(...a);
const held = () => rows("SELECT chars FROM held WHERE id = 0")[0].chars;
const sumOf = (...chs) => chs.flatMap((c) => rows("SELECT blobs FROM segments WHERE channel = ?", c))
  .flatMap((r) => JSON.parse(r.blobs)).reduce((n, b) => n + b.length, 0);

// a store written by the Worker before the index
const old = new OldRelay(ctxOver(db), env);
const c3 = [b("cone_aaaaaaaaaaaaaaaaaaaaaaaaa"), b("ctwo-bbbbbbbbbbbbbbbbbbbbbbbbb"), b("cthree_ccccccccccccccccccccccc")];
await push(old, C, c3.slice(0, 2));
await push(old, C, c3.slice(2));
await push(old, D, [b("dee1"), b("dee2"), b("dee3")]);
check("old store has no seen table", rows("SELECT name FROM sqlite_master WHERE name = 'seen'").length, 0);

let relay = new NewRelay(ctxOver(db), env);
check("c reads back whole", await get(relay, C), c3);
check("c is not indexed yet", rows("SELECT * FROM indexed WHERE channel = ?", C).length, 0);
check("a repeat answers 200", await push(relay, C, c3), 200);
check("a repeat adds nothing", await get(relay, C), c3);
check("the repeat indexed c", rows("SELECT * FROM indexed WHERE channel = ?", C).length, 1);
check("c's digests are held", rows("SELECT COUNT(*) AS n FROM seen WHERE channel = ?", C)[0].n, 3);
const c4 = [...c3, b("cfour_dddddddddddddddddddddddd")];
check("one new among repeats, twice in one push", await push(relay, C, [c3[1], c4[3], c4[3]]), 200);
check("c holds it once, last", await get(relay, C), c4);
check("c from 3", await get(relay, C, now, 3), [c4[3]]);
check("c's digests follow", rows("SELECT COUNT(*) AS n FROM seen WHERE channel = ?", C)[0].n, 4);

// restarted: a new instance over the same store
relay = new NewRelay(ctxOver(db), env);
check("a repeat after a restart adds nothing", (await push(relay, C, c4), await get(relay, C)), c4);
check("d indexed by a push that grows it", (await push(relay, D, [b("dee3"), b("dee4"), b("dee1")]), await get(relay, D)), [b("dee1"), b("dee2"), b("dee3"), b("dee4")]);
check("d's digests", rows("SELECT COUNT(*) AS n FROM seen WHERE channel = ?", D)[0].n, 4);

// a new channel is indexed from its first push
check("e first push", await push(relay, E, [b("x1"), b("y1")]), 200);
check("e indexed at once", rows("SELECT * FROM indexed WHERE channel = ?", E).length, 1);
check("e grows by what is new", (await push(relay, E, [b("y1"), b("z1")]), await get(relay, E)), [b("x1"), b("y1"), b("z1")]);

// held counts what is stored, whatever path took the push
check("held matches the segments", held(), sumOf(C, D, E));
check("channels.chars match", rows("SELECT chars FROM channels WHERE channel = ?", C)[0].chars, sumOf(C));

// pushes racing on a channel still being indexed: no blob twice, none lost
const F = "f".repeat(64);
const old2 = new OldRelay(ctxOver(db), env);
const many = Array.from({ length: 30 }, (_, i) => b(`f${i}_${"z".repeat(20)}`));
await push(old2, F, many.slice(0, 20));
relay = new NewRelay(ctxOver(db), env);
await Promise.all([
  push(relay, F, [...many.slice(0, 20), many[20], many[21]]),
  push(relay, F, [many[21], many[22], many[23]]),
  push(relay, F, [many[0], many[24]]),
  push(relay, F, many.slice(25)),
]);
const f = await get(relay, F);
check("racing pushes: every blob once", [...new Set(f)].length === f.length && f.length, 30);
check("racing pushes: all held", [...f].sort(), [...many].sort());
await push(relay, F, many);
check("racing pushes: a later repeat adds nothing", (await get(relay, F)).length, 30);
check("racing pushes: f indexed in the end", rows("SELECT * FROM indexed WHERE channel = ?", F).length, 1);
check("racing pushes: digests cover f", rows("SELECT COUNT(*) AS n FROM seen WHERE channel = ?", F)[0].n, 30);
check("held still matches", held(), sumOf(C, D, E, F));

// a channel grown without its digests while a push takes them (no path in
// this Worker does that; an older writer would) is compared by reading it
const G = "g".repeat(64);
const g = Array.from({ length: 6 }, (_, i) => b(`g${i}_${"q".repeat(20)}`));
await push(old2, G, g.slice(0, 3));
relay = new NewRelay(ctxOver(db), env);
const real = crypto.subtle.digest.bind(crypto.subtle);
let calls = 0;
crypto.subtle.digest = async (alg, data) => {
  // digests 1-3 are the push's blobs, 4-6 G's snapshot: the 6th lands
  // while the snapshot is hashed
  if (++calls === 6) {
    db.exec("BEGIN");
    old2.append(G, old2.segmentsOf(G).at(-1), [g[3]]);
    db.prepare("UPDATE held SET chars = chars + ? WHERE id = 0").run(g[3].length);
    db.prepare("UPDATE channels SET chars = chars + ? WHERE channel = ?").run(g[3].length, G);
    db.exec("COMMIT");
  }
  return real(alg, data);
};
await push(relay, G, [g[3], g[4], g[0]]);
crypto.subtle.digest = real;
check("grown unindexed meanwhile: the change landed mid-push", calls >= 6, true);
check("grown unindexed meanwhile: every blob once", await get(relay, G), g.slice(0, 5));
check("grown unindexed meanwhile: not indexed by that push", rows("SELECT * FROM indexed WHERE channel = ?", G).length, 0);
check("grown unindexed meanwhile: the next push indexes it", (await push(relay, G, [g[5], g[1]]), await get(relay, G)), g);
check("grown unindexed meanwhile: indexed", rows("SELECT COUNT(*) AS n FROM seen WHERE channel = ?", G)[0].n, 6);
check("held after the older writer", held(), sumOf(C, D, E, F, G));

// expiry drops a channel's digests with it
const later = now + 2 * 24 * 3600 * 1000;
await get(relay, E, later);
check("expired: e gone", await get(relay, E, later), []);
check("expired: e's digests gone", rows("SELECT COUNT(*) AS n FROM seen WHERE channel = ?", E)[0].n, 0);
check("expired: e not indexed", rows("SELECT * FROM indexed WHERE channel = ?", E).length, 0);
check("expired: e pushed again is whole", (await push(relay, E, [b("x1")], later), await get(relay, E, later)), [b("x1")]);
check("held after expiry", held(), sumOf(C, D, E, F, G));

// the shortest blob a relay takes, and one character less
check("a 54-character blob is not a push", await push(relay, E, ["s".repeat(54)], later), 400);
check("nor beside one that is", await push(relay, E, [b("ok"), "s".repeat(54)], later), 400);
check("refused whole", await get(relay, E, later), [b("x1")]);
check("a 55-character blob is", await push(relay, E, ["s".repeat(55)], later), 200);

// a GET without `from` is the whole channel, written a page at a time
const paged = new NewRelay(ctxOver(db), { ...env, PAGE_BYTES: "130" });
const H = "7".repeat(64);
const h = Array.from({ length: 9 }, (_, i) => b(`h${i}`));
await push(paged, H, h.slice(0, 7), later);
const whole = await paged.handle("GET", H, null, "", later, null);
const reader = whole.body.getReader();
const chunks = [];
for (;;) {
  const { done, value } = await reader.read();
  if (done) break;
  chunks.push(new TextDecoder().decode(value));
  // a push that lands while the answer is read is included from there
  if (chunks.length === 1) await push(paged, H, h.slice(7), later);
}
check("whole: read in pages", chunks.length > 2, true);
check("whole: the same text as one answer", chunks.join(""), JSON.stringify({ blobs: h }));
check("whole: what a paged read finds", await get(paged, H, later), await (async () => {
  const all = [];
  for (let from = 0; ; ) {
    const page = await (await paged.handle("GET", H, null, "", later, from)).json();
    all.push(...page.blobs);
    if (page.next === undefined) return all;
    from = page.next;
  }
})());
check("whole: an empty channel", await (await paged.handle("GET", "8".repeat(64), null, "", later, null)).text(), '{"blobs":[]}');
check("whole: a page from the last blob", await (await paged.handle("GET", H, null, "", later, 8)).text(), JSON.stringify({ blobs: [h[8]] }));

// a channel dropped while its whole answer is read cuts the answer short
const DROPPED = "6".repeat(64);
await push(paged, DROPPED, h, later);
const cut = await paged.handle("GET", DROPPED, null, "", later, null);
const cutReader = cut.body.getReader();
const cutChunks = [];
let cutError = null;
try {
  for (;;) {
    const { done, value } = await cutReader.read();
    if (done) break;
    cutChunks.push(new TextDecoder().decode(value));
    if (cutChunks.length === 1) paged.expire(later + 2 * 86400000);
  }
} catch (e) {
  cutError = e.message;
}
check("whole: a channel dropped while read errors the answer", cutError, "channel dropped while read");
check("whole: and what was written does not parse", (() => {
  try {
    JSON.parse(cutChunks.join(""));
    return "parses";
  } catch {
    return "unparseable";
  }
})(), "unparseable");

// a held blob is counted with the rows it adds, 320 beyond its characters,
// as a store's size grows: in a store of 1000, two of the shortest (375 each)
// fit and a third does not, while one of 600 (920) fits alone.
const rowsStore = (name) => {
  const d = new DatabaseSync(join(dir, `${name}.db`));
  const r = new NewRelay(ctxOver(d), { LEGACY_UNSTAMPED: "1", MAX_HELD_CHARS: "1000", EXPIRE_DAYS: "1" });
  return { r, held: () => d.prepare("SELECT chars FROM held WHERE id = 0").all()[0].chars };
};
{
  const { r, held: h } = rowsStore("rows-short");
  check("rows: a short blob counts its characters and 320", [await push(r, C, [b("r1")]), h()], [200, 375]);
  check("rows: a second fits", [await push(r, D, [b("r2")]), h()], [200, 750]);
  check("rows: a third crosses 1000", [await push(r, E, [b("r3")]), h()], [507, 750]);
  check("rows: a repeat adds nothing, so it still fits", [await push(r, C, [b("r1")]), h()], [200, 750]);
}
{
  const { r, held: h } = rowsStore("rows-pair");
  check("rows: two in one push count twice", [await push(r, C, [b("r4"), b("r5")]), h()], [200, 750]);
}
{
  const { r, held: h } = rowsStore("rows-long");
  check("rows: one long blob fits alone", [await push(r, C, ["L".repeat(600)]), h()], [200, 920]);
  check("rows: and then a short one crosses", [await push(r, C, [b("r6")]), h()], [507, 920]);
}

console.log(failures === 0 ? "HARNESS: 0 failures" : `HARNESS: ${failures} failure(s)`);
process.exit(failures === 0 ? 0 : 1);
