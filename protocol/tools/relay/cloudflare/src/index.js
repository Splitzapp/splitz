// The bill relay (SPEC.md §15.5) as a Cloudflare Worker, for an origin that
// stays up when no laptop does.
//
//     POST /c/<channel>   {"blobs": [...], "work": "<nonce>"}  -> {"ok": true}
//     GET  /c/<channel>                                       -> {"blobs": [...]}
//     GET  /c/<channel>?from=<n>                   -> {"blobs": [...], "next": <m>}
//
// The same two routes, answers and bounds as tools/relay/server.py: a channel
// is 64 lower-case hex digits, a blob MIN_BLOB_CHARS to MAX_BLOB_CHARS, a body at most
// MAX_BODY_BYTES, everything held at most MAX_HELD_CHARS, each blob counted as
// its characters and ROW_CHARS more. A push of a blob the
// channel already holds adds nothing; fetch answers every blob in the order it
// first arrived. It stores ciphertext under channel digests and can read none
// of it; nothing here logs a blob.
//
// Every channel lives in one Durable Object's SQLite store, so a push is
// checked against the whole store's bound and applied whole or not at all.
// A channel's blobs are kept in segments: rows of up to SEGMENT_CHARS blob
// characters each, as a JSON array, in arrival order. The store is priced
// per row read and written, so a fetch reads one row per segment, and a push
// reads one `seen` row per blob it carries and the channel's last segment,
// and writes that segment, any new ones, one `seen` row per new blob and two
// counters. The first push to a channel written before `seen` reads every
// segment of it once.
//
// A public origin takes pushes from anyone. Two rules price what one sender
// stores and bound how long it stays, and neither names the sender; neither
// stops one sender filling the store. Filling an empty one at the bits asked
// takes 16 pushes of the largest body and about 1.1 × 10^12 SHA-256 hashes
// in all, after which every push is 507 until expiry frees room:
//   - a push carries work (SPEC.md §15.5): a decimal nonce whose SHA-256 over
//     "splitz-relay-work-v1|<channel>|<h>|<nonce>", <h> the hex SHA-256 of
//     every blob's own SHA-256 in order, has `workBits` leading zero bits. That is WORK_BASE, one
//     more per doubling of the push's units — its characters ÷ 1024 rounded
//     up, or its number of blobs where that is more, so a blob's own rows
//     are paid for however short it is — and up to 8 more as the store fills,
//     so filling it costs more the fuller it is. Too little is 428 with the
//     base asked now as `work`; checking it is one hash over the blobs'
//     digests;
//   - a channel nobody has pushed to for EXPIRE_DAYS is dropped, so what a
//     stranger wrote does not stay once they stop.
// A push with no `work` is 428 too, unless LEGACY_UNSTAMPED is "1": then it
// is held to the per-address bound below instead, for clients built before
// pushes carried work.
// There is no bound per channel: anybody holding an invite knows its channel,
// and one that filled it would stop every other participant's pushes.
// What these turn away: a push whose work is short, which a client stamps
// again at the base the answer names; under LEGACY_UNSTAMPED, several devices
// behind one address adding more than a day's bound between them, and a bill nobody has written to in EXPIRE_DAYS,
// which a device that still holds it pushes again on its next sync. Expiry
// runs before a fetch is answered and before a push is compared with what the
// channel holds, so that push stores everything it carries.
//
// Under LEGACY_UNSTAMPED, one client address adds at most MAX_SOURCE_CHARS
// of unstamped pushes in a UTC day; past it the push is 429. An IPv6 sender
// is counted by its /64: one connection is handed a whole /64,
// so counting single addresses would hand each sender 2^64 bounds. An address
// is held only as SHA-256 of a random salt kept for that UTC day and the
// address. A day's salt is deleted with that day's counts, after which
// nothing here maps a count back to an address.

import { DurableObject } from "cloudflare:workers";

const MAX_BLOB_CHARS = 64 * 1024;
// The shortest frame a reader parses (SPEC.md §11.3): a version byte, the
// 24-byte nonce and the 16-byte tag, 41 bytes, which is 55 base64url
// characters. A version 2 frame is at least 1065 bytes, 1420 characters; a
// version 1 frame, still opened, may be as short as this.
const MIN_BLOB_CHARS = 55;
const MAX_BODY_BYTES = 32 * 1024 * 1024;
// One page of a fetch (SPEC.md §15.5): blobs while each one's characters plus
// 3, its quotes and a comma, total at most this, and always at least one.
// The PAGE_BYTES var lowers it, so a test reaches a page's edge without
// pushing 8 MiB; a client follows `next` and never needs to know it.
const PAGE_BYTES = 8 * 1024 * 1024;
const PAGE_FROM = /^[0-9]{1,20}$/;
// The most blob characters one segment row holds. A blob is at most
// MAX_BLOB_CHARS, so it always fits an empty segment, and a row's JSON is at
// most 4 × SEGMENT_CHARS + 2 bytes (one-character blobs), under the store's
// 8 MB row bound. The SEGMENT_CHARS var lowers it, so a test crosses
// segment edges with small pushes.
const SEGMENT_CHARS = 1024 * 1024;
// What a held blob is counted as beyond its characters: its `seen` row, that
// row's index entry and its place in a segment, which take 233 to 284 bytes
// on SQLite whatever the blob's length. MAX_HELD_CHARS then bounds the store's
// size, not its characters alone, for short blobs as for long ones. The
// ROW_CHARS var replaces it, so a test can fill a store by characters.
const ROW_CHARS = 320;
const CHANNEL = /^[0-9a-f]{64}$/;
const DAY_MS = 24 * 60 * 60 * 1000;
const WORK_BASE = 16;
const WORK_UNIT_CHARS = 1024;
const NONCE = /^[0-9]{1,20}$/;
// A blob is a sealed frame, base64url with no padding (§11.3): anything else
// is no client's, and a character then counts the same in every relay.
const BLOB = /^[A-Za-z0-9_-]+$/;

// The base at a store holding `held` of `maxHeld`, and the leading zero bits
// a push of `blobs` blobs and `chars` characters needs at `base`.
export const workBase = (held, maxHeld) => WORK_BASE + Math.floor((8 * held) / maxHeld);
export const workBits = (chars, blobs, base) => {
  const units = Math.max(1, Math.ceil(chars / WORK_UNIT_CHARS), blobs);
  return base + (units - 1).toString(2).replace(/^0$/, "").length;
};

const sha256 = async (bytes) => new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
const utf8 = (text) => new TextEncoder().encode(text);

// The hex SHA-256 of every blob's own SHA-256, `each`, in order:
// fixed-length pieces, so no other list of blobs hashes to it.
const blobsDigest = async (each) => {
  const all = new Uint8Array(32 * each.length);
  each.forEach((d, i) => all.set(d, 32 * i));
  return hex(await sha256(all));
};

// The leading zero bits of `nonce`'s stamp, on `channel`, of the blobs whose
// own SHA-256 digests are `each`, in order.
export const workDone = async (channel, each, nonce) => {
  const digest = await sha256(utf8(`splitz-relay-work-v1|${channel}|${await blobsDigest(each)}|${nonce}`));
  let bits = 0;
  for (const byte of digest) {
    if (byte !== 0) return bits + Math.clz32(byte) - 24;
    bits += 8;
  }
  return bits;
};

// The part of an address one sender controls: an IPv4 address whole, an IPv6
// address's first 64 bits.
export const sourceOf = (address) => {
  if (!address.includes(":")) return address;
  const [head, tail = ""] = address.toLowerCase().split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const groups = address.includes("::")
    ? [...left, ...Array(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right]
    : left;
  return `${groups.slice(0, 4).map((g) => g.replace(/^0+(?=.)/, "")).join(":")}::/64`;
};

const hex = (bytes) => [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");

// The text of `body`, a byte stream, or null once it passes MAX_BODY_BYTES:
// counted as it arrives, so a chunked body with no Content-Length is bounded
// too.
const boundedText = async (body) => {
  if (body === null) return "";
  const reader = body.getReader();
  const parts = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.length;
    if (size > MAX_BODY_BYTES) {
      await reader.cancel();
      return null;
    }
    parts.push(value);
  }
  const all = new Uint8Array(size);
  let at = 0;
  for (const part of parts) {
    all.set(part, at);
    at += part.length;
  }
  return new TextDecoder().decode(all);
};

const answer = (status, payload) =>
  new Response(JSON.stringify(payload), {
    status,
    headers: { "Content-Type": "application/json" },
  });

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const parts = url.pathname.replace(/^\/+|\/+$/g, "").split("/");
    if (parts.length !== 2 || parts[0] !== "c" || !CHANNEL.test(parts[1])) {
      return answer(404, { error: "not a channel" });
    }
    if (request.method !== "GET" && request.method !== "POST") {
      return answer(405, { error: "GET or POST" });
    }
    const from = url.searchParams.getAll("from");
    if (request.method === "GET" && from.length > 0 && (from.length !== 1 || !PAGE_FROM.test(from[0]))) {
      return answer(400, { error: "not a page" });
    }
    const declared = Number(request.headers.get("Content-Length") ?? "0");
    if (declared > MAX_BODY_BYTES) {
      return answer(413, { error: `a body over ${MAX_BODY_BYTES} bytes` });
    }
    const store = env.RELAY.get(env.RELAY.idFromName("relay"));
    // Read only for an unstamped push under LEGACY_UNSTAMPED.
    const source = request.headers.get("CF-Connecting-IP") ?? "";
    return store.handle(
      request.method,
      parts[1],
      // Passed as a stream: an RPC argument is bounded at 32 MiB serialized,
      // which a body at MAX_BODY_BYTES passes once framed.
      request.method === "POST" ? request.body : null,
      source,
      Date.now(),
      request.method === "GET" && from.length === 1 ? Number(from[0]) : null,
    );
  },
};

export class Relay extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.maxHeld = Number(env.MAX_HELD_CHARS ?? 512 * 1024 * 1024);
    this.maxSource = Number(env.MAX_SOURCE_CHARS ?? 64 * 1024 * 1024);
    this.rowChars = Number(env.ROW_CHARS ?? ROW_CHARS);
    this.expireMs = Number(env.EXPIRE_DAYS ?? 180) * DAY_MS;
    this.legacy = env.LEGACY_UNSTAMPED === "1";
    const pageBytes = Number(env.PAGE_BYTES ?? PAGE_BYTES);
    this.pageBytes = pageBytes >= 1 && pageBytes <= PAGE_BYTES ? pageBytes : PAGE_BYTES;
    const segmentChars = Number(env.SEGMENT_CHARS ?? SEGMENT_CHARS);
    this.segmentChars = segmentChars >= 1 && segmentChars <= SEGMENT_CHARS ? segmentChars : SEGMENT_CHARS;
    // `first` is the channel index of the segment's first blob.
    this.sql.exec(
      "CREATE TABLE IF NOT EXISTS segments (channel TEXT NOT NULL, first INTEGER NOT NULL, " +
        "chars INTEGER NOT NULL, blobs TEXT NOT NULL, " +
        "PRIMARY KEY (channel, first)) WITHOUT ROWID",
    );
    this.sql.exec("CREATE TABLE IF NOT EXISTS held (id INTEGER PRIMARY KEY CHECK (id = 0), chars INTEGER NOT NULL)");
    this.sql.exec("INSERT OR IGNORE INTO held (id, chars) VALUES (0, 0)");
    this.sql.exec(
      "CREATE TABLE IF NOT EXISTS channels (channel TEXT PRIMARY KEY, chars INTEGER NOT NULL, last INTEGER NOT NULL)",
    );
    this.sql.exec("CREATE INDEX IF NOT EXISTS channels_last ON channels (last)");
    // `sources` held raw addresses; its replacement holds salted digests.
    this.sql.exec("DROP TABLE IF EXISTS sources");
    this.sql.exec(
      "CREATE TABLE IF NOT EXISTS source_days (source TEXT NOT NULL, day INTEGER NOT NULL, chars INTEGER NOT NULL, " +
        "PRIMARY KEY (source, day))",
    );
    this.sql.exec("CREATE TABLE IF NOT EXISTS salts (day INTEGER PRIMARY KEY, salt TEXT NOT NULL)");
    // The hex SHA-256 of every blob of a channel listed in `indexed`, so a
    // push is compared with what the channel holds without reading it. A
    // channel is listed from its first push, or once a push has found the
    // digests of everything it held before (a store written before these).
    this.sql.exec(
      "CREATE TABLE IF NOT EXISTS seen (channel TEXT NOT NULL, digest TEXT NOT NULL, " +
        "PRIMARY KEY (channel, digest)) WITHOUT ROWID",
    );
    this.sql.exec("CREATE TABLE IF NOT EXISTS indexed (channel TEXT PRIMARY KEY)");
    // A store written before segments held one row per blob in `blobs`;
    // those move into segments in arrival order. Blobs held before
    // `channels` existed are counted into it, stamped as written now, so the
    // expiry clock starts rather than dropping them.
    if (this.sql.exec("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'blobs'").toArray().length > 0) {
      ctx.storage.transactionSync(() => {
        if (this.sql.exec("SELECT COUNT(*) AS n FROM channels").one().n === 0) {
          this.sql.exec(
            "INSERT INTO channels (channel, chars, last) " +
              "SELECT channel, SUM(LENGTH(blob)), ? FROM blobs GROUP BY channel",
            Date.now(),
          );
        }
        const byChannel = new Map();
        for (const { channel, blob } of this.sql.exec("SELECT channel, blob FROM blobs ORDER BY seq")) {
          if (!byChannel.has(channel)) byChannel.set(channel, []);
          byChannel.get(channel).push(blob);
        }
        for (const [channel, blobs] of byChannel) this.append(channel, null, blobs);
        this.sql.exec("DROP TABLE blobs");
      });
    }
  }

  // The last segment of `channel` with its blobs parsed, or null for none.
  lastSegmentOf(channel) {
    const r = this.sql
      .exec("SELECT first, chars, blobs FROM segments WHERE channel = ? ORDER BY first DESC LIMIT 1", channel)
      .toArray()[0];
    return r === undefined ? null : { first: r.first, chars: r.chars, blobs: JSON.parse(r.blobs) };
  }

  // How many blobs `channel` holds.
  countOf(channel) {
    const last = this.lastSegmentOf(channel);
    return last === null ? 0 : last.first + last.blobs.length;
  }

  // Every segment of `channel`, in order, with its blobs parsed.
  segmentsOf(channel) {
    return this.sql
      .exec("SELECT first, chars, blobs FROM segments WHERE channel = ? ORDER BY first", channel)
      .toArray()
      .map((r) => ({ first: r.first, chars: r.chars, blobs: JSON.parse(r.blobs) }));
  }

  // Writes `fresh` after `last`, the channel's last segment (null for none):
  // into it while it has room, then into new segments.
  append(channel, last, fresh) {
    let seg = last === null ? null : { ...last, blobs: [...last.blobs] };
    let dirty = false;
    const write = () => {
      if (seg === null || !dirty) return;
      this.sql.exec(
        "INSERT INTO segments (channel, first, chars, blobs) VALUES (?, ?, ?, ?) " +
          "ON CONFLICT (channel, first) DO UPDATE SET chars = excluded.chars, blobs = excluded.blobs",
        channel,
        seg.first,
        seg.chars,
        JSON.stringify(seg.blobs),
      );
    };
    for (const b of fresh) {
      if (seg === null || (seg.blobs.length > 0 && seg.chars + b.length > this.segmentChars)) {
        write();
        seg = { first: seg === null ? 0 : seg.first + seg.blobs.length, chars: 0, blobs: [] };
      }
      seg.blobs.push(b);
      seg.chars += b.length;
      dirty = true;
    }
    write();
  }

  // One page of `channel` from index `from`, as §15.5 answers it, reading
  // one segment row at a time from the one holding `from` until the page is
  // full, so at most one segment and one page are held at once.
  pageOf(channel, from) {
    const taken = [];
    let size = 0;
    let more = false;
    let row = this.sql
      .exec(
        "SELECT first, blobs FROM segments WHERE channel = ? AND first <= ? ORDER BY first DESC LIMIT 1",
        channel,
        from,
      )
      .toArray()[0];
    while (row !== undefined && !more) {
      let index = row.first;
      for (const b of JSON.parse(row.blobs)) {
        if (index++ < from) continue;
        const cost = b.length + 3;
        if (taken.length > 0 && size + cost > this.pageBytes) {
          more = true;
          break;
        }
        taken.push(b);
        size += cost;
      }
      if (!more) {
        row = this.sql
          .exec(
            "SELECT first, blobs FROM segments WHERE channel = ? AND first > ? ORDER BY first LIMIT 1",
            channel,
            row.first,
          )
          .toArray()[0];
      }
    }
    return more ? { blobs: taken, next: from + taken.length } : { blobs: taken };
  }

  // Every blob of `channel`, as the one page with no `next` that a GET
  // without `from` answers (§15.5), written a page (pageOf) at a time as the
  // answer is read, so a channel of any size is never held whole. A push
  // that lands while it is read is included from where it lands. A channel
  // dropped while it is read errors the stream, so the answer is cut short
  // before its closing `]}` and no client reads it as the whole channel.
  wholeOf(channel) {
    const encoder = new TextEncoder();
    let from = 0;
    let opened = false;
    return new ReadableStream({
      pull: (controller) => {
        const page = this.pageOf(channel, from);
        if (opened && page.blobs.length === 0) {
          controller.error(new Error("channel dropped while read"));
          return;
        }
        if (page.blobs.length > 0) {
          const items = page.blobs.map((b) => JSON.stringify(b)).join(",");
          controller.enqueue(encoder.encode(`${opened ? "," : '{"blobs":['}${items}`));
          opened = true;
          from += page.blobs.length;
        }
        if (page.next === undefined) {
          controller.enqueue(encoder.encode(opened ? "]}" : '{"blobs":[]}'));
          controller.close();
        }
      },
    });
  }

  // Drops every channel last pushed to before `now - expireMs`, and every
  // day's count and salt older than yesterday.
  expire(now) {
    const cutoff = now - this.expireMs;
    const stale = this.sql.exec("SELECT channel, chars FROM channels WHERE last < ?", cutoff).toArray();
    if (stale.length > 0) {
      this.ctx.storage.transactionSync(() => {
        for (const { channel, chars } of stale) {
          this.sql.exec("DELETE FROM segments WHERE channel = ?", channel);
          this.sql.exec("DELETE FROM seen WHERE channel = ?", channel);
          this.sql.exec("DELETE FROM indexed WHERE channel = ?", channel);
          this.sql.exec("DELETE FROM channels WHERE channel = ?", channel);
          this.sql.exec("UPDATE held SET chars = chars - ? WHERE id = 0", chars);
        }
      });
    }
    const yesterday = Math.floor(now / DAY_MS) - 1;
    this.sql.exec("DELETE FROM source_days WHERE day < ?", yesterday);
    this.sql.exec("DELETE FROM salts WHERE day < ?", yesterday);
  }

  // What `source` is counted under on `day`: a digest of that day's salt and
  // the address, never the address.
  async sourceKey(source, day) {
    let row = this.sql.exec("SELECT salt FROM salts WHERE day = ?", day).toArray()[0];
    if (row === undefined) {
      this.sql.exec(
        "INSERT OR IGNORE INTO salts (day, salt) VALUES (?, ?)",
        day,
        hex(crypto.getRandomValues(new Uint8Array(32))),
      );
      row = this.sql.exec("SELECT salt FROM salts WHERE day = ?", day).one();
    }
    return hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${row.salt}|${sourceOf(source)}`)));
  }

  async handle(method, channel, body, source = "", now = Date.now(), from = null) {
    if (method === "GET") {
      this.expire(now);
      if (from !== null) return answer(200, this.pageOf(channel, from));
      return new Response(this.wholeOf(channel), {
        status: 200,
        headers: { "Content-Type": "application/json" },
      });
    }
    const raw = await boundedText(body);
    if (raw === null) {
      return answer(413, { error: `a body over ${MAX_BODY_BYTES} bytes` });
    }
    let blobs;
    let work;
    try {
      ({ blobs, work } = JSON.parse(raw || "{}"));
      if (
        !Array.isArray(blobs) ||
        blobs.some((b) => typeof b !== "string" || !BLOB.test(b) || b.length < MIN_BLOB_CHARS)
      ) {
        throw new Error();
      }
      if (work !== undefined && (typeof work !== "string" || !NONCE.test(work))) throw new Error();
    } catch {
      return answer(400, { error: "not a push" });
    }
    if (blobs.some((b) => b.length > MAX_BLOB_CHARS)) {
      return answer(413, { error: `a blob over ${MAX_BLOB_CHARS} characters` });
    }
    // Taken before anything is read: the digests are awaited, and every step
    // after them runs without yielding, so no other push lands in between.
    const each = await Promise.all(blobs.map((b) => sha256(utf8(b))));
    const done = work === undefined ? -1 : await workDone(channel, each, work);
    const digests = each.map(hex);
    // A channel from before `seen` is indexed by this push when nothing
    // reaches it while its digests are taken: the count it had then is
    // compared with the count it has once nothing more can land.
    let backfill = null;
    if (this.sql.exec("SELECT 1 FROM indexed WHERE channel = ?", channel).toArray().length === 0) {
      const held = this.segmentsOf(channel).flatMap((seg) => seg.blobs);
      if (held.length > 0) {
        backfill = { count: held.length, digests: await Promise.all(held.map(async (b) => hex(await sha256(utf8(b))))) };
      }
    }
    const day = Math.floor(now / DAY_MS);
    const counted = work === undefined && this.legacy ? await this.sourceKey(source, day) : null;
    this.expire(now);
    const base = workBase(this.sql.exec("SELECT chars FROM held WHERE id = 0").one().chars, this.maxHeld);
    if (work === undefined && !this.legacy) {
      return answer(428, { error: "a push carries work", work: base });
    }
    if (work !== undefined && done < workBits(blobs.reduce((n, b) => n + b.length, 0), blobs.length, base)) {
      return answer(428, { error: "not enough work", work: base });
    }
    // A repeat is the ordinary case, not an error: sync is idempotent, and a
    // relay that grew on every retry would punish a flaky connection.
    const count = this.countOf(channel);
    let indexed = this.sql.exec("SELECT 1 FROM indexed WHERE channel = ?", channel).toArray().length > 0;
    const index = count === 0 || indexed ? "now" : backfill !== null && backfill.count === count ? "backfill" : "no";
    const seen = new Set(index === "backfill" ? backfill.digests : []);
    if (index === "no") {
      // Grown while its digests were taken, which only a writer that keeps
      // no digests does: compared by reading it, and indexed by a later push.
      for (const seg of this.segmentsOf(channel)) for (const b of seg.blobs) seen.add(b);
    }
    const isSeen = (b, d) =>
      index === "no"
        ? seen.has(b)
        : seen.has(d) || this.sql.exec("SELECT 1 FROM seen WHERE channel = ? AND digest = ?", channel, d).toArray().length > 0;
    const fresh = [];
    const freshDigests = [];
    for (let i = 0; i < blobs.length; i++) {
      if (!isSeen(blobs[i], digests[i])) {
        seen.add(index === "no" ? blobs[i] : digests[i]);
        fresh.push(blobs[i]);
        freshDigests.push(digests[i]);
      }
    }
    const markIndex = () => {
      if (index === "no" || indexed) return;
      if (index === "backfill") {
        for (const d of backfill.digests) {
          this.sql.exec("INSERT OR IGNORE INTO seen (channel, digest) VALUES (?, ?)", channel, d);
        }
      }
      this.sql.exec("INSERT OR IGNORE INTO indexed (channel) VALUES (?)", channel);
      indexed = true;
    };
    const grow = fresh.reduce((n, b) => n + b.length + this.rowChars, 0);
    if (grow === 0) {
      if (index === "backfill") this.ctx.storage.transactionSync(markIndex);
      return answer(200, { ok: true });
    }
    const held = this.sql.exec("SELECT chars FROM held WHERE id = 0").one().chars;
    if (held + grow > this.maxHeld) {
      return answer(507, { error: "the relay is full" });
    }
    const sent =
      counted === null
        ? 0
        : (this.sql.exec("SELECT chars FROM source_days WHERE source = ? AND day = ?", counted, day).toArray()[0]
            ?.chars ?? 0);
    if (counted !== null && sent + grow > this.maxSource) {
      return answer(429, { error: "this address has pushed its bound for today" });
    }
    this.ctx.storage.transactionSync(() => {
      this.append(channel, this.lastSegmentOf(channel), fresh);
      markIndex();
      if (index !== "no") {
        for (const d of freshDigests) {
          this.sql.exec("INSERT OR IGNORE INTO seen (channel, digest) VALUES (?, ?)", channel, d);
        }
      }
      this.sql.exec("UPDATE held SET chars = chars + ? WHERE id = 0", grow);
      this.sql.exec(
        "INSERT INTO channels (channel, chars, last) VALUES (?, ?, ?) " +
          "ON CONFLICT (channel) DO UPDATE SET chars = chars + excluded.chars, last = excluded.last",
        channel,
        grow,
        now,
      );
      if (counted !== null) {
        this.sql.exec(
          "INSERT INTO source_days (source, day, chars) VALUES (?, ?, ?) " +
            "ON CONFLICT (source, day) DO UPDATE SET chars = chars + excluded.chars",
          counted,
          day,
          grow,
        );
      }
    });
    return answer(200, { ok: true });
  }
}
