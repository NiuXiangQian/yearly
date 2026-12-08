package family.yearly.app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.IBinder
import android.os.Build
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

class UploadService : Service() {
    private val scope = CoroutineScope(Dispatchers.Main.immediate)
    private var monitor: Job? = null
    private val queue get() = (application as YearlyApplication).uploads
    private val api get() = (application as YearlyApplication).api

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "原片上传", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) }
        )
        startForeground(NOTIFICATION_ID, notification(0, 0))
        monitor?.cancel()
        monitor = scope.launch {
            // Keep one quiet notification while a batch is active, including retry backoff.
            combine(queue.items, api.account) { items, account ->
                val active = if (account == null) emptyList()
                    else items.filter { it.transferring && it.owner == account.id && it.site == api.currentSite }
                active.size to active.count { it.phase == "waiting" }
            }.distinctUntilChanged().collect { (count, waiting) ->
                if (count == 0) {
                    if (api.account.value == null) queue.pauseAll()
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf(startId)
                } else if (Build.VERSION.SDK_INT < 33 ||
                    ContextCompat.checkSelfPermission(this@UploadService, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
                ) {
                    manager.notify(NOTIFICATION_ID, notification(count, waiting))
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun notification(count: Int, waiting: Int): Notification {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE)
        val message = when {
            count == 0 -> "正在准备上传"
            count == waiting -> "$waiting 项等待网络恢复"
            waiting > 0 -> "${count - waiting} 项上传任务，$waiting 项等待网络恢复"
            else -> "$count 项原片上传任务"
        }
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("Yearly 原片上传")
            .setContentText(message)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private companion object {
        const val CHANNEL = "yearly-uploads"
        const val NOTIFICATION_ID = 101
    }
}
