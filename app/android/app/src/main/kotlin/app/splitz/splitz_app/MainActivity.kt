package app.splitz.splitz_app

import android.app.ActivityOptions
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.PersistableBundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

/**
 * Same-device pairing (zeconnect CONNECT §2.1): starts the wallet's
 * activity for `zeconnect.action.PAIR` with the wallet's package set, the
 * offer in the `zeconnect.extra.OFFER` extra, and nothing else. The package
 * comes from the registry Dart ships; an intent without one is never sent.
 * On Android 14 and later the intent shares this app's identity
 * (`setShareIdentityEnabled`), so the wallet can name this app and return
 * to it (§2.2); [ReturnActivity] forwards the return here, and it goes to
 * Dart as `returnText`, and a wake (§2.2) as `wake`; `wakeAndroid` wakes the
 * wallet back. While the wallet is in front this app keeps the
 * network through [HandoffService] (Android 15 and later), until Dart
 * calls `endHandoff`.
 */
class MainActivity : FlutterActivity() {
    /**
     * FLAG_SECURE: no screenshot, screen recording or recents thumbnail shows
     * a bill, amount or address. Set in profile and release builds. A
     * debug build (Flutter debug mode, which checks addresses on testnet: main.dart
     * payNetwork) leaves it off, so `adb screencap` and the emulator's
     * display can show the app; with it on, both show only black. The mode
     * is the Flutter embedding's, not the APK's debuggable flag: a profile
     * APK is debuggable (FlutterPlugin.kt profile `initWith(debug)`).
     */
    override fun onCreate(savedInstanceState: Bundle?) {
        if (!io.flutter.BuildConfig.DEBUG) {
            window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        }
        // Not on a recreation or from Recents, which hand over an intent
        // already dealt with.
        if (savedInstanceState == null && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
            launchReturn = intent.takeIf { it.action == ReturnActivity.RETURN_ACTION }
                ?.getStringExtra(ReturnActivity.RETURN_EXTRA)
                ?.takeIf { ReturnActivity.RETURN_TEXT.matches(it) }
        }
        super.onCreate(savedInstanceState)
    }

    /** The return text (§2.2) that started this activity, until Dart takes it (`launchReturn`). */
    private var launchReturn: String? = null

    private var handoffChannel: MethodChannel? = null

    /**
     * A return forwarded by [ReturnActivity] while this app runs. One that
     * starts the app instead is kept for Dart ([launchReturn]).
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action != ReturnActivity.RETURN_ACTION) return
        val text = intent.getStringExtra(ReturnActivity.RETURN_EXTRA) ?: return
        when {
            ReturnActivity.RETURN_TEXT.matches(text) -> handoffChannel?.invokeMethod("returnText", text)
            text == ReturnActivity.WAKE_TEXT -> handoffChannel?.invokeMethod("wake", text)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        handoffChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).also { ch -> ch
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Whether a wallet can learn this app's package and
                    // return to it (§2.2): setShareIdentityEnabled and the
                    // wallet's getLaunchedFromPackage are API 34.
                    "canReturn" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
                    "openAndroid" -> {
                        val pkg = call.argument<String>("package")
                        val offer = call.argument<String>("offer")
                        val certs = call.argument<List<String>>("certs")
                        val name = call.argument<String>("name")
                        if (pkg.isNullOrEmpty() || offer.isNullOrEmpty() || certs.isNullOrEmpty() || name.isNullOrEmpty()) {
                            result.error("bad_args", "package, offer, certs and name are required", null)
                        } else {
                            result.success(openWallet(pkg, offer, certs, name))
                        }
                    }
                    // §2.2: the wallet's turn, once message 2 is stored.
                    "wakeAndroid" -> {
                        val pkg = call.argument<String>("package")
                        val certs = call.argument<List<String>>("certs")
                        if (pkg.isNullOrEmpty() || certs.isNullOrEmpty()) {
                            result.error("bad_args", "package and certs are required", null)
                        } else {
                            result.success(wakeWallet(pkg, certs))
                        }
                    }
                    // The hand-off no longer needs the network in the
                    // background: message 2 is at the mailbox, or the
                    // pairing ended.
                    "endHandoff" -> {
                        endHandoff()
                        result.success(null)
                    }
                    "launchReturn" -> {
                        result.success(launchReturn)
                        launchReturn = null
                    }
                    "launchAndroid" -> {
                        val pkg = call.argument<String>("package")
                        if (pkg.isNullOrEmpty()) {
                            result.error("bad_args", "package is required", null)
                        } else {
                            result.success(launchWallet(pkg))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        // `backupExcluded`: whether this app is out of backup, as the
        // manifest's android:allowBackup="false" leaves FLAG_ALLOW_BACKUP
        // off. The same for every path; read only.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STORAGE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "backupExcluded" ->
                        result.success(applicationInfo.flags and ApplicationInfo.FLAG_ALLOW_BACKUP == 0)
                    else -> result.notImplemented()
                }
            }
        // `copySensitive`: copies `text` with EXTRA_IS_SENSITIVE, so Android
        // 13 and later keep it out of the clipboard preview and keyboard
        // suggestions. `seconds` is iOS's expiry; Android has none.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CLIPBOARD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "copySensitive" -> {
                        val text = call.argument<String>("text")
                        if (text == null) {
                            result.error("bad_args", "text is required", null)
                        } else {
                            val clip = ClipData.newPlainText("", text)
                            clip.description.extras = PersistableBundle().apply {
                                putBoolean(IS_SENSITIVE, true)
                            }
                            (getSystemService(CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(clip)
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * "opened"; "notInstalled" when no activity of [pkg] takes the action;
     * "untrusted" when [pkg] is signed with none of [certs] (SHA-256 of the
     * signing certificate, lower-case hex), and the offer is not sent.
     * [HandoffService] starts first, while this app is still in front, as a
     * foreground service must; it is stopped again when the wallet does not
     * open.
     */
    private fun openWallet(pkg: String, offer: String, certs: List<String>, name: String): String {
        val intent = Intent(PAIR_ACTION).setPackage(pkg).putExtra(OFFER_EXTRA, offer)
        if (intent.resolveActivity(packageManager) == null) return "notInstalled"
        if (!signedWithOneOf(pkg, certs)) return "untrusted"
        holdNetwork(name)
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startActivity(intent, ActivityOptions.makeBasic().setShareIdentityEnabled(true).toBundle())
            } else {
                startActivity(intent)
            }
            "opened"
        } catch (_: ActivityNotFoundException) {
            endHandoff()
            "notInstalled"
        }
    }

    /**
     * The wallet's wake (§2.2): the intent of [openWallet] to the same
     * package and certificates, with the wake text in place of the offer.
     * "opened", "notInstalled" or "untrusted"; nothing is held.
     */
    private fun wakeWallet(pkg: String, certs: List<String>): String {
        val intent = Intent(PAIR_ACTION).setPackage(pkg).putExtra(OFFER_EXTRA, ReturnActivity.WAKE_TEXT)
        if (intent.resolveActivity(packageManager) == null) return "notInstalled"
        if (!signedWithOneOf(pkg, certs)) return "untrusted"
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startActivity(intent, ActivityOptions.makeBasic().setShareIdentityEnabled(true).toBundle())
            } else {
                startActivity(intent)
            }
            "opened"
        } catch (_: ActivityNotFoundException) {
            "notInstalled"
        }
    }

    /**
     * Starts [HandoffService] on Android 15 and later, where an app out of
     * sight loses the network (the background firewall chain); earlier
     * versions have no such chain. When the system refuses the start the
     * hand-off goes ahead without it.
     */
    private fun holdNetwork(wallet: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) return
        HandoffService.hold(this, wallet)
    }

    private fun endHandoff() = HandoffService.release(this)

    /** Whether [pkg] is signed with a certificate whose SHA-256 is in [certs]. */
    private fun signedWithOneOf(pkg: String, certs: List<String>): Boolean {
        val wanted = certs.mapNotNull { hexBytes(it) }
        if (wanted.isEmpty()) return false
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                wanted.any { packageManager.hasSigningCertificate(pkg, it, PackageManager.CERT_INPUT_SHA256) }
            } else {
                @Suppress("DEPRECATION")
                val sigs = packageManager.getPackageInfo(pkg, PackageManager.GET_SIGNATURES).signatures
                    ?: return false
                // Before API 28 an app with several signers is accepted only
                // when every signer is one of [certs].
                val sha = MessageDigest.getInstance("SHA-256")
                sigs.isNotEmpty() && sigs.all { s ->
                    val d = sha.digest(s.toByteArray())
                    wanted.any { it.contentEquals(d) }
                }
            }
        } catch (_: PackageManager.NameNotFoundException) {
            false
        }
    }

    /** The 32 bytes of 64 lower-case hex digits, or null. */
    private fun hexBytes(hex: String): ByteArray? {
        if (!Regex("^[0-9a-f]{64}$").matches(hex)) return null
        return ByteArray(32) { i -> hex.substring(2 * i, 2 * i + 2).toInt(16).toByte() }
    }

    /**
     * Brings [pkg] to the front through its launcher activity, with no data:
     * "opened", or "notInstalled" when [pkg] has none on this device.
     */
    private fun launchWallet(pkg: String): String {
        val intent = packageManager.getLaunchIntentForPackage(pkg) ?: return "notInstalled"
        return try {
            startActivity(intent)
            "opened"
        } catch (_: ActivityNotFoundException) {
            "notInstalled"
        }
    }

    companion object {
        private const val CHANNEL = "app.splitz/wallet_handoff"
        private const val STORAGE_CHANNEL = "app.splitz/storage"
        private const val CLIPBOARD_CHANNEL = "app.splitz/clipboard"
        // ClipDescription.EXTRA_IS_SENSITIVE (API 33, android.jar); written
        // out so the clip carries it on every API level.
        private const val IS_SENSITIVE = "android.content.extra.IS_SENSITIVE"
        private const val PAIR_ACTION = "zeconnect.action.PAIR"
        private const val OFFER_EXTRA = "zeconnect.extra.OFFER"
    }
}
