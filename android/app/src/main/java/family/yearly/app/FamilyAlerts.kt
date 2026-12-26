package family.yearly.app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.content.ContextCompat
import kotlinx.coroutines.*
import org.json.JSONObject

data class UploadBatchAlert(val id: String, val lastId: Int, val caption: String)

/** Receipt is per installation and independent of per-photo read state. */
object FamilyAlerts {
    const val OPEN = "family.yearly.app.OPEN_UPLOADS"
    private const val CHANNEL = "family-uploads"
    private const val ID = 7393
    private fun preferences(context: Context) = context.getSharedPreferences(CHANNEL, Context.MODE_PRIVATE)

    fun wantsAlerts(context: Context, scope: String) = preferences(context).getBoolean("enabled:$scope", true)

    fun canPost(context: Context): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java)
        return manager.areNotificationsEnabled() &&
            manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
    }

    fun enabled(context: Context, scope: String) = wantsAlerts(context, scope) && canPost(context)

    // Upload progress and family alerts share the same system permission.
    fun claimPermissionRequest(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(context,
                Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return false
        val prefs = context.getSharedPreferences("upload-preferences", Context.MODE_PRIVATE)
        if (prefs.getBoolean("asked_for_notifications", false)) return false
        prefs.edit().putBoolean("asked_for_notifications", true).apply()
        return true
    }

    internal fun isUntouchedDefault(storedOff: Boolean, channelExists: Boolean) = storedOff && !channelExists

    fun startSession(context: Context, scope: String) {
        // Startup used to persist false even without a choice. Turning alerts on even once
        // created this channel, so preserve every off choice when the channel exists.
        val manager = context.getSystemService(NotificationManager::class.java)
        if (isUntouchedDefault(!wantsAlerts(context, scope), manager.getNotificationChannel(CHANNEL) != null)) {
            preferences(context).edit().putBoolean("enabled:$scope", true).apply()
        }
        reconcile(context, scope)
    }

    fun clear(context: Context) {
        context.getSystemService(JobScheduler::class.java).cancel(ID)
        clearDelivered(context.getSystemService(NotificationManager::class.java))
    }

    fun configure(context: Context, scope: String, value: Boolean) {
        preferences(context).edit().putBoolean("enabled:$scope", value).apply()
        reconcile(context, scope)
    }

    fun reconcile(context: Context, scope: String) {
        if (!enabled(context, scope)) { clear(context); return }
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "家人新上传", NotificationManager.IMPORTANCE_DEFAULT)
        )
        val jobs = context.getSystemService(JobScheduler::class.java)
        if (jobs.getPendingJob(ID) == null) {
            jobs.schedule(JobInfo.Builder(ID, ComponentName(context, FamilyRefreshJob::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setPeriodic(15 * 60 * 1000L).build())
        }
    }

    private fun clearDelivered(manager: NotificationManager) {
        manager.activeNotifications.filter { it.id == ID }.forEach { manager.cancel(it.tag, ID) }
    }

    private val batchId = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
    fun validId(value: String?): String? = value?.takeIf { batchId.matches(it) }

    fun summaryPath(context: Context, scope: String): String {
        val last = preferences(context).getInt("batch-last:$scope", 0)
        return "/family/updates/summary?after=$last"
    }

    internal fun batchAlert(row: JSONObject): UploadBatchAlert? {
        val id = validId(row.text("batch_id")) ?: return null
        val photos = row.getInt("photos")
        val videos = row.getInt("videos")
        val count = listOfNotNull(
            if (photos > 0) "$photos 张照片" else null,
            if (videos > 0) "$videos 个视频" else null,
        ).joinToString("和 ")
        return UploadBatchAlert(id, row.getInt("last_id"), row.getString("uploader") + "上传了 " + count)
    }

    internal fun arrivals(response: JSONObject, previous: Int): List<UploadBatchAlert> {
        if (response.getInt("unread") == 0) return emptyList()
        return response.objects("batches").mapNotNull(::batchAlert).filter { it.lastId > previous }
    }

    fun observe(context: Context, scope: String, response: JSONObject, background: Boolean): List<UploadBatchAlert> {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (response.getInt("unread") == 0) {
            clearDelivered(manager)
            return emptyList()
        }
        val key = "batch-last:$scope"
        val prefs = preferences(context)
        val fresh = arrivals(response, prefs.getInt(key, 0))
        if (background && !enabled(context, scope)) return emptyList()
        for (alert in fresh) {
            if (background) {
                if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(context,
                        Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return emptyList()
                // PendingIntent identity excludes extras. Give each batch its own URI and notification tag.
                val intent = Intent(context, MainActivity::class.java).setAction(OPEN)
                    .setData(Uri.fromParts("yearly-upload", alert.id, null))
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                val action = PendingIntent.getActivity(context, ID, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                manager.notify(alert.id, ID, Notification.Builder(context, CHANNEL)
                    .setSmallIcon(android.R.drawable.ic_menu_gallery).setAutoCancel(true).setOnlyAlertOnce(true)
                    .setContentTitle(alert.caption).setContentText("点按查看本次上传")
                    .setVisibility(Notification.VISIBILITY_PRIVATE).setContentIntent(action).build())
            }
            prefs.edit().putInt(key, alert.lastId).apply()
        }
        return fresh
    }
}

class FamilyRefreshJob : JobService() {
    private var work: Job? = null

    override fun onStartJob(params: JobParameters): Boolean {
        work = CoroutineScope(Dispatchers.Main.immediate).launch {
            try {
                val api = (application as YearlyApplication).api
                if (api.currentSite.isBlank()) {
                    api.configure(api.savedSite)
                }
                if (api.account.value == null) api.restore()
                val scope = api.scope
                if (api.account.value != null && FamilyAlerts.enabled(this@FamilyRefreshJob, scope)) {
                    val value = api.getObject(FamilyAlerts.summaryPath(this@FamilyRefreshJob, scope), refresh = true)
                    ensureActive()
                    if (scope == api.scope) FamilyAlerts.observe(this@FamilyRefreshJob, scope, value, true)
                }
            } catch (cancel: CancellationException) {
                throw cancel
            } catch (_: Exception) {
                // A temporary outage does not affect upload jobs or discard unread notices.
            } finally {
                if (isActive) jobFinished(params, false)
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        work?.cancel()
        return false
    }
}
