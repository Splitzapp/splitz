package app.splitz.splitz_app

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * A wallet's return after same-device pairing (zeconnect CONNECT §2.2):
 * the explicit intent `zeconnect.action.RETURN` with the return text in the
 * `zeconnect.extra.RETURN` extra. Any installed app can send it, so the
 * extra is read only as a `String` of the return-text form; the pairing
 * itself decides whether it matches. The extra may instead be exactly
 * [WAKE_TEXT], the wallet's wake: it is this app's turn to read the mailbox
 * (§2.2). A valid text is forwarded to
 * [MainActivity] in its own task, and this activity, which shows nothing,
 * finishes.
 */
class ReturnActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val text = if (intent?.action == RETURN_ACTION) intent.getStringExtra(RETURN_EXTRA) else null
        if (text != null && (RETURN_TEXT.matches(text) || text == WAKE_TEXT)) {
            startActivity(
                Intent(this, MainActivity::class.java)
                    .setAction(RETURN_ACTION)
                    .putExtra(RETURN_EXTRA, text)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            )
        }
        finish()
    }

    companion object {
        const val RETURN_ACTION = "zeconnect.action.RETURN"
        const val RETURN_EXTRA = "zeconnect.extra.RETURN"

        /** `zeconnect1r:` and the base64url of 32 bytes, no padding. */
        val RETURN_TEXT = Regex("^zeconnect1r:[A-Za-z0-9_-]{43}$")
        /** A wake (§2.2): carries nothing; it only hands this app the turn. */
        const val WAKE_TEXT = "zeconnect1w"
    }
}
