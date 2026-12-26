package uniffi.splitz_ffi

import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL

/// A SPEC.md §15.5 relay over HTTP: `POST <origin>/c/<channel>` with
/// `{"blobs":[…],"work":"…"}` adds blobs, `GET <origin>/c/<channel>?from=<n>` returns
/// the channel's blobs a page at a time.
///
/// The library decides what goes on the wire and what an answer means
/// (`relayChannelUrl`, `relayPushBatches`, `relayPushBody`, `relayWorkAsked`,
/// `relayPushAnswer`, `relayPageUrl`, `relayFetchPage`, `openBlobs`); this
/// class moves the bytes with `HttpURLConnection`, which every JVM and every
/// Android API level carries. An answer is read whatever its HTTP status: the
/// body says whether the relay took a push.
///
/// Every call blocks, so on Android they run off the main thread. Every
/// failure raises `SplitzException.Host`, whose `transient` says whether
/// retrying later could succeed: a relay that could not be reached, or that
/// refused or answered with something that is not a channel, is transient; an
/// origin carrying a query or a fragment, a channel that is not 64 lower-case
/// hex digits, or a blob that is not base64url of 55 to 65536 characters, is
/// not.
class SplitzRelay(
    /// A scheme, a host and an optional path. The channel is appended to it.
    val origin: String,
    /// Applied to connecting and to reading, each.
    private val timeoutMillis: Int = 30_000,
) {
    init {
        relayChannelUrl(origin, "")
    }

    /// Adds `blobs` to `channel`. Pushing a blob the channel already holds
    /// changes nothing, so a retry cannot create a duplicate. An empty list
    /// makes no request. The push carries work (§15.5), stamped at 16 bits
    /// and once more at the base a refusal asks for, so it is slow to call.
    fun push(channel: String, blobs: List<String>) {
        // Checks the channel, even when there is nothing to push.
        relayPageUrl(origin, channel, 0u)
        val url = relayChannelUrl(origin, channel)
        // One request carries at most 16 MiB; each group is a push of its own.
        for (batch in relayPushBatches(blobs)) pushOne(url, channel, batch)
    }

    private fun pushOne(url: String, channel: String, blobs: List<String>) {
        val body = relayPushBody(channel, blobs, 16u) ?: return
        val answer = exchange("POST", url, body)
        val asked = relayWorkAsked(answer, 16u)
        if (asked == null) {
            relayPushAnswer(answer)
            return
        }
        relayPushAnswer(exchange("POST", url, relayPushBody(channel, blobs, asked)!!))
    }

    /// The blobs `channel` holds from its `from`th on, in order, a page at a
    /// time (§15.5): each page's are handed to `take`, and the next page is
    /// asked for only once `take` has returned true.
    fun fetchPages(channel: String, from: UInt = 0u, take: (List<String>) -> Boolean) {
        var at = from
        repeat(relayMaxPages().toInt()) {
            val page = relayFetchPage(exchange("GET", relayPageUrl(origin, channel, at), null), at)
            if (!take(page.blobs)) return
            at = page.next ?: return
        }
        throw SplitzException.Host("The relay answered more than ${relayMaxPages()} pages", true)
    }

    /// The entries the channel of `billId` holds, each once, including ones
    /// the caller already has; merging them is idempotent. Every page is read
    /// and opened before the next is asked for, and of the blobs that do not
    /// open under `billKey` only their number is kept, so whatever a relay
    /// answers takes one page of memory at most beyond the bill's own entries.
    /// Under a key that is not this bill's (`foreignKey`) nothing is kept and
    /// no further page is read.
    fun pull(billId: String, billKey: String): OpenedBlobs {
        val entries = LinkedHashSet<String>()
        var read = 0u
        var unopenable = 0u
        var tooNew = 0u
        var foreignKey = false
        fetchPages(channelForBill(billId)) { blobs ->
            val opened = openBlobs(blobs, billId, billKey)
            read += blobs.size.toUInt()
            entries.addAll(opened.entries)
            unopenable += opened.unopenable
            tooNew += opened.tooNew
            foreignKey = opened.foreignKey
            !foreignKey
        }
        if (foreignKey) return OpenedBlobs(listOf(), read, 0u, true)
        return OpenedBlobs(entries.toList(), unopenable, tooNew, false)
    }

    private fun exchange(method: String, url: String, body: String?): String {
        var connection: HttpURLConnection? = null
        try {
            connection = URL(url).openConnection() as? HttpURLConnection
                ?: throw IOException("$url is not an HTTP URL")
            connection.requestMethod = method
            connection.connectTimeout = timeoutMillis
            connection.readTimeout = timeoutMillis
            if (body != null) {
                val bytes = body.toByteArray(Charsets.UTF_8)
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                connection.setFixedLengthStreamingMode(bytes.size)
                connection.outputStream.use { it.write(bytes) }
            }
            val stream: InputStream? =
                if (connection.responseCode >= 400) connection.errorStream else connection.inputStream
            return stream?.use { String(it.readBytes(), Charsets.UTF_8) } ?: ""
        } catch (e: IOException) {
            throw SplitzException.Host("Could not reach the relay: $e", true)
        } finally {
            connection?.disconnect()
        }
    }
}
