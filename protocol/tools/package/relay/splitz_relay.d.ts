import type { OpenedBlobs } from "./splitz_ffi.js";

/** A SPEC.md §15.5 relay over HTTP. Every failure throws `SplitzErrorHost`. */
export declare class SplitzRelay {
  /** A scheme, a host and an optional path; the channel is appended to it. */
  readonly origin: string;
  constructor(origin: string, options?: { fetch?: typeof globalThis.fetch });
  /** Adds `blobs` to `channel`; a blob already held changes nothing. */
  push(channel: string, blobs: string[]): Promise<void>;
  /**
   * The blobs `channel` holds from its `from`th on, a page at a time: the next
   * page is asked for once `take` has returned, unless it returned `false`.
   */
  fetchPages(
    channel: string,
    take: (blobs: string[]) => boolean | void | Promise<boolean | void>,
    from?: number,
  ): Promise<void>;
  /** The entries the bill's channel holds, each once, and how many blobs did not open. */
  pull(billId: string, billKey: string): Promise<OpenedBlobs>;
}
