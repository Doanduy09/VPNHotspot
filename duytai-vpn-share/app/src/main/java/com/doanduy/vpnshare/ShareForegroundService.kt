package com.doanduy.vpnshare

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

class ShareForegroundService : Service() {
    private val job = Job()
    private val scope = CoroutineScope(Dispatchers.Main.immediate + job)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                scope.launch {
                    ShareController.stop()
                    stopSelf()
                }
                return START_NOT_STICKY
            }
        }
        ensureChannel()
        startForeground(NOTIF_ID, buildNotification("Đang share VPN…"))
        scope.launch {
            while (isActive) {
                val st = ShareController.status()
                val text = if (st.running) {
                    "VPN ${st.vpn.ifBlank { "?" }} → ${st.tether.ifBlank { "tether?" }}"
                } else {
                    "Share đang tắt"
                }
                val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                nm.notify(NOTIF_ID, buildNotification(text))
                if (!st.running) {
                    stopSelf()
                    break
                }
                delay(5_000)
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        job.cancel()
        super.onDestroy()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Duytai VPN Share", NotificationManager.IMPORTANCE_LOW)
        )
    }

    private fun buildNotification(content: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stop = PendingIntent.getService(
            this, 1,
            Intent(this, ShareForegroundService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_menu_share)
            .setContentTitle("Duytai VPN Share")
            .setContentText(content)
            .setContentIntent(open)
            .addAction(0, "Tắt", stop)
            .setOngoing(true)
            .build()
    }

    companion object {
        const val CHANNEL = "duytai_vpnshare"
        const val NOTIF_ID = 7901
        const val ACTION_STOP = "com.doanduy.vpnshare.STOP"
    }
}
