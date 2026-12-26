import Foundation

/// A SPEC.md §15.5 relay over HTTP: `POST <origin>/c/<channel>` with
/// `{"blobs":[…],"work":"…"}` adds blobs, `GET <origin>/c/<channel>?from=<n>` returns
/// the channel's blobs a page at a time.
///
/// The library decides what goes on the wire and what an answer means
/// (`relayChannelUrl`, `relayPushBatches`, `relayPushBody`, `relayWorkAsked`,
/// `relayPushAnswer`, `relayPageUrl`, `relayFetchPage`, `openBlobs`); this
/// class moves the bytes with the `URLSession` it is given. An answer is read
/// whatever its HTTP status: the body says whether the relay took a push.
///
/// Every failure throws `SplitzError.Host`, whose `transient` says whether
/// retrying later could succeed: a relay that could not be reached, or that
/// refused or answered with something that is not a channel, is transient; an
/// origin carrying a query or a fragment, a channel that is not 64 lower-case
/// hex digits, or a blob that is not base64url of 55 to 65536 characters, is
/// not.
public final class SplitzRelay {
    /// A scheme, a host and an optional path. The channel is appended to it.
    public let origin: String
    private let session: URLSession

    public init(origin: String, session: URLSession = .shared) throws {
        _ = try relayChannelUrl(origin: origin, channel: "")
        self.origin = origin
        self.session = session
    }

    /// Adds `blobs` to `channel`. Pushing a blob the channel already holds
    /// changes nothing, so a retry cannot create a duplicate. An empty list
    /// makes no request.
    public func push(channel: String, blobs: [String]) async throws {
        // The push carries work (§15.5), stamped at 16 bits and once more at
        // the base a refusal asks for.
        // Checks the channel, even when there is nothing to push.
        _ = try relayPageUrl(origin: origin, channel: channel, from: 0)
        let url = try relayChannelUrl(origin: origin, channel: channel)
        // One request carries at most 16 MiB; each group is a push of its own.
        for batch in try relayPushBatches(blobs: blobs) {
            try await pushOne(url: url, channel: channel, blobs: batch)
        }
    }

    private func pushOne(url: String, channel: String, blobs: [String]) async throws {
        guard let body = try relayPushBody(channel: channel, blobs: blobs, base: 16) else { return }
        let answer = try await exchange(method: "POST", url: url, body: body)
        guard let asked = relayWorkAsked(body: answer, done: 16),
              let again = try relayPushBody(channel: channel, blobs: blobs, base: asked) else {
            try relayPushAnswer(body: answer)
            return
        }
        try relayPushAnswer(body: try await exchange(method: "POST", url: url, body: again))
    }

    /// The blobs `channel` holds from its `from`th on, in order, a page at a
    /// time (§15.5): each page's are handed to `take`, and the next page is
    /// asked for only once `take` has returned true.
    public func fetchPages(
        channel: String, from: UInt32 = 0, take: ([String]) throws -> Bool
    ) async throws {
        var at = from
        for _ in 0..<relayMaxPages() {
            let url = try relayPageUrl(origin: origin, channel: channel, from: at)
            let page = try relayFetchPage(
                body: try await exchange(method: "GET", url: url, body: nil), from: at)
            guard try take(page.blobs), let next = page.next else { return }
            at = next
        }
        throw SplitzError.Host(
            detail: "The relay answered more than \(relayMaxPages()) pages", transient: true)
    }

    /// The entries the channel of `billId` holds, each once, including ones
    /// the caller already has; merging them is idempotent. Every page is read
    /// and opened before the next is asked for, and of the blobs that do not
    /// open under `billKey` only their number is kept, so whatever a relay
    /// answers takes one page of memory at most beyond the bill's own entries.
    /// Under a key that is not this bill's (`foreignKey`) nothing is kept and
    /// no further page is read.
    public func pull(billId: String, billKey: String) async throws -> OpenedBlobs {
        var entries: [String] = []
        var held = Set<String>()
        var read: UInt32 = 0
        var unopenable: UInt32 = 0
        var tooNew: UInt32 = 0
        var foreignKey = false
        try await fetchPages(channel: channelForBill(billId: billId)) { blobs in
            let opened = openBlobs(blobs: blobs, billId: billId, billKey: billKey)
            read &+= UInt32(truncatingIfNeeded: blobs.count)
            for entry in opened.entries where held.insert(entry).inserted { entries.append(entry) }
            unopenable &+= opened.unopenable
            tooNew &+= opened.tooNew
            foreignKey = opened.foreignKey
            return !foreignKey
        }
        if foreignKey {
            return OpenedBlobs(entries: [], unopenable: read, tooNew: 0, foreignKey: true)
        }
        return OpenedBlobs(
            entries: entries, unopenable: unopenable, tooNew: tooNew, foreignKey: false)
    }

    private func exchange(method: String, url: String, body: String?) async throws -> String {
        guard let address = URL(string: url) else {
            throw SplitzError.Host(
                detail: "Could not reach the relay: \(url) is not a URL", transient: true)
        }
        var request = URLRequest(url: address)
        request.httpMethod = method
        if let body = body {
            request.httpBody = Data(body.utf8)
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let session = self.session
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            session.dataTask(with: request) { data, _, error in
                if let error = error {
                    continuation.resume(throwing: SplitzError.Host(
                        detail: "Could not reach the relay: \(error.localizedDescription)",
                        transient: true))
                } else {
                    continuation.resume(returning: data ?? Data())
                }
            }.resume()
        }
        return String(decoding: data, as: UTF8.self)
    }
}
