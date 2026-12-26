// A SPEC.md §15.5 relay over HTTP: `POST <origin>/c/<channel>` with
// `{"blobs":[…],"work":"…"}` adds blobs, `GET <origin>/c/<channel>?from=<n>` returns
// the channel's blobs a page at a time.
//
// The library decides what goes on the wire and what an answer means
// (`relay_channel_url`, `relay_push_batches`, `relay_push_body`,
// `relay_work_asked`, `relay_push_answer`, `relay_page_url`,
// `relay_fetch_page`, `open_blobs`); this class moves the bytes with the
// `fetch` it is given, the global one of Node 18 and later by default. An
// answer is read whatever its HTTP status: the body says whether the relay
// took a push.
//
// Every failure throws `SplitzErrorHost`, whose `transient` says whether
// retrying later could succeed: a relay that could not be reached, or that
// refused or answered with something that is not a channel, is transient; an
// origin carrying a query or a fragment, a channel that is not 64 lower-case
// hex digits, or a blob that is not base64url of 55 to 65536 characters, is
// not.
import {
  SplitzErrorHost,
  channel_for_bill,
  open_blobs,
  relay_channel_url,
  relay_fetch_page,
  relay_max_pages,
  relay_page_url,
  relay_push_answer,
  relay_push_batches,
  relay_push_body,
  relay_work_asked,
} from "./splitz_ffi.js";

export class SplitzRelay {
  /// `origin` is a scheme, a host and an optional path; the channel is
  /// appended to it. `options.fetch` replaces the global `fetch`, so a wallet
  /// that routes its traffic sends bill sync the same way.
  constructor(origin, options = {}) {
    relay_channel_url(origin, "");
    this.origin = origin;
    this._fetch = options.fetch ?? globalThis.fetch;
    if (typeof this._fetch !== "function") {
      throw new SplitzErrorHost("This runtime has no fetch: pass options.fetch", false);
    }
  }

  /// Adds `blobs` to `channel`. Pushing a blob the channel already holds
  /// changes nothing, so a retry cannot create a duplicate. An empty list
  /// makes no request. The push carries work (§15.5), stamped at 16 bits
  /// and once more at the base a refusal asks for.
  async push(channel, blobs) {
    // Checks the channel, even when there is nothing to push.
    relay_page_url(this.origin, channel, 0);
    const url = relay_channel_url(this.origin, channel);
    // One request carries at most 16 MiB; each group is a push of its own.
    for (const batch of relay_push_batches(blobs)) {
      await this._pushOne(url, channel, batch);
    }
  }

  async _pushOne(url, channel, blobs) {
    const body = relay_push_body(channel, blobs, 16);
    if (body === undefined) return;
    const answer = await this._exchange("POST", url, body);
    const asked = relay_work_asked(answer, 16);
    if (asked === undefined) {
      relay_push_answer(answer);
      return;
    }
    relay_push_answer(await this._exchange("POST", url, relay_push_body(channel, blobs, asked)));
  }

  /// The blobs `channel` holds from its `from`th on, in order, a page at a
  /// time (§15.5): each page's are handed to `take`, awaited before the next
  /// page is asked for. Returning `false` from it ends the read.
  async fetchPages(channel, take, from = 0) {
    for (let pages = 0; pages < relay_max_pages(); pages++) {
      const url = relay_page_url(this.origin, channel, from);
      const page = relay_fetch_page(await this._exchange("GET", url, undefined), from);
      if ((await take(page.blobs)) === false || page.next === undefined) return;
      from = page.next;
    }
    throw new SplitzErrorHost(`The relay answered more than ${relay_max_pages()} pages`, true);
  }

  /// The entries the channel of `billId` holds, each once, including ones the
  /// caller already has; merging them is idempotent. Every page is read and
  /// opened before the next is asked for, and of the blobs that do not open
  /// under `billKey` only their number is kept, so whatever a relay answers
  /// takes one page of memory at most beyond the bill's own entries. Under a
  /// key that is not this bill's (`foreign_key`) nothing is kept and no
  /// further page is read. Answers what `open_blobs` does.
  async pull(billId, billKey) {
    const entries = new Set();
    let [read, unopenable, too_new, foreign_key] = [0, 0, 0, false];
    await this.fetchPages(channel_for_bill(billId), (blobs) => {
      const opened = open_blobs(blobs, billId, billKey);
      read += blobs.length;
      for (const entry of opened.entries) entries.add(entry);
      unopenable += opened.unopenable;
      too_new += opened.too_new;
      foreign_key = opened.foreign_key;
      return !foreign_key;
    });
    if (foreign_key) return { entries: [], unopenable: read, too_new: 0, foreign_key };
    return { entries: [...entries], unopenable, too_new, foreign_key };
  }

  async _exchange(method, url, body) {
    try {
      const response = await this._fetch(url, {
        method,
        body,
        headers: body === undefined ? {} : { "Content-Type": "application/json; charset=utf-8" },
      });
      return await response.text();
    } catch (e) {
      throw new SplitzErrorHost(`Could not reach the relay: ${e?.cause ?? e}`, true);
    }
  }
}
