package app.splitz.splitz_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder

/**
 * Keeps this app on the network while a wallet on this phone is in front
 * during same-device pairing (zeconnect CONNECT §2.1, §2.2): this app must
 * still read message 1 and send message 2 while the wallet asks for its
 * passcode and the person approves.
 *
 * From Android 15 an app whose process state is TOP_SLEEPING or below
 * loses the network a few seconds after it leaves the screen
 * (NetworkPolicyManager `BACKGROUND_THRESHOLD_STATE`, the background
 * firewall chain). A `shortService` foreground service holds
 * PROCESS_STATE_FOREGROUND_SERVICE, above that threshold, for at most three
 * minutes, with no permission beyond FOREGROUND_SERVICE. Below Android 15
 * there is no such chain and this service is not started.
 *
 * [MainActivity] starts it while this app is in front, just before the
 * wallet opens, and stops it when Dart releases the hand-off (message 2 is
 * at the mailbox, or the pairing ended), when this app is back in front, or
 * when the wallet could not be opened. [onTimeout] stops it at the system's
 * limit. Without the notification permission the notification is not shown
 * and the service still runs.
 */
class HandoffService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    /**
     * Goes to the foreground first, as a service started by
     * `startForegroundService` must before it may stop, then stops at once
     * when the hold was released meanwhile ([release]).
     */
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val wallet = intent?.getStringExtra(WALLET_EXTRA)?.takeIf { it.isNotBlank() } ?: "your wallet"
        try {
            startForeground(NOTIFICATION_ID, notification(wallet), ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE)
        } catch (_: RuntimeException) {
            // ForegroundServiceStartNotAllowedException or a refused type:
            // the hand-off goes ahead without the hold.
            stopSelf()
            return START_NOT_STICKY
        }
        foreground = true
        if (!wanted) stopSelf()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        foreground = false
        super.onDestroy()
    }

    /** The short-service limit (API 34). */
    override fun onTimeout(startId: Int) = stopSelf()

    /** The short-service limit (API 35 and later). */
    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()

    private fun notification(wallet: String): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Connecting a wallet", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shown while a wallet on this phone approves connecting to Splitz."
                setShowBadge(false)
            },
        )
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_connect)
            .setContentTitle("Connecting to $wallet")
            .setContentText("Approve in $wallet to finish connecting.")
            .setContentIntent(open)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            // On a locked screen: no wallet name.
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(
                Notification.Builder(this, CHANNEL_ID)
                    .setSmallIcon(R.drawable.ic_stat_connect)
                    .setContentTitle("Connecting a wallet")
                    .setCategory(Notification.CATEGORY_PROGRESS)
                    .build(),
            )
            .build()
    }

    companion object {
        const val WALLET_EXTRA = "app.splitz.extra.WALLET"

        // Main thread only: MainActivity's calls and this service's
        // callbacks all run there.
        private var wanted = false
        private var foreground = false

        /** Starts the hold for [wallet]; false when the system refused. */
        fun hold(context: android.content.Context, wallet: String): Boolean {
            wanted = true
            return try {
                context.startForegroundService(Intent(context, HandoffService::class.java).putExtra(WALLET_EXTRA, wallet))
                true
            } catch (_: RuntimeException) {
                // ForegroundServiceStartNotAllowedException, SecurityException
                wanted = false
                false
            }
        }

        /**
         * Ends the hold. A service not yet in the foreground is left to
         * stop itself there ([onStartCommand]): stopping it before
         * `startForeground` is not allowed.
         */
        fun release(context: android.content.Context) {
            wanted = false
            if (foreground) context.stopService(Intent(context, HandoffService::class.java))
        }
        private const val CHANNEL_ID = "wallet_connect"
        private const val NOTIFICATION_ID = 1
    }
}
