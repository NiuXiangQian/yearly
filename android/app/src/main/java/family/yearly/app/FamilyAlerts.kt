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
import android.os.Build
import androidx.core.content.ContextCompat
import kotlinx.coroutines.*
import org.json.JSONObject

/** One privacy-preserving alert per installation. The server keeps unread status per account. */
object FamilyAlerts {
    const val OPEN = "family.yearly.app.OPEN_UPLOADS"
    private const val CHANNEL = "family-uploads"
    private const val ID = 7393
    private fun preferences(context: Context) = context.getSharedPreferences(CHANNEL, Context.MODE_PRIVATE)

    fun enabled(context: Context, scope: String) = preferences(context).getBoolean("enabled:$scope", false)

    fun clear(context: Context) {
        context.getSystemService(JobScheduler::class.java).cancel(ID)
        context.getSystemService(NotificationManager::class.java).cancel(ID)
    }

    fun configure(context: Context, scope: String, value: Boolean) {
        preferences(context).edit().putBoolean("enabled:$scope", value).apply()
        if (!value) { clear(context); return }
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

    internal fun isNewArrival(unread: Int, latest: Int, previous: Int): Boolean =
        unread > 0 && latest > previous

    fun observe(context: Context, scope: String, response: JSONObject, background: Boolean): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java)
        val count = response.getInt("unread")
        val key = "latest:$scope"
        val last = preferences(context).getInt(key, 0)
        val current = response.getInt("latest_id")
        if (count == 0) manager.cancel(ID)
        val fresh = isNewArrival(count, current, last)
        if (fresh && background && enabled(context, scope)) {
            if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(context,
                    Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return false
            val intent = Intent(context, MainActivity::class.java).setAction(OPEN)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            val action = PendingIntent.getActivity(context, ID, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            manager.notify(ID, Notification.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_menu_gallery).setAutoCancel(true)
                .setContentTitle("家庭相册有新上传").setContentText("家人有新上传，点按查看。")
                .setVisibility(Notification.VISIBILITY_PRIVATE).setContentIntent(action).build())
        }
        preferences(context).edit().putInt(key, current).apply()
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
                    val value = api.getObject("/family/updates/summary", refresh = true)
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
