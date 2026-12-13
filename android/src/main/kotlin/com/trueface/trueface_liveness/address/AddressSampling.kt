package com.trueface.trueface_liveness.address

import android.Manifest
import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.os.Build
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingRequest
import com.google.android.gms.location.LocationServices
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** Configuration handed over by Dart after `address/start`. */
internal data class AddressSamplingConfig(
    val baseUrl: String,
    val token: String,
    val windowEndsAtMs: Long,
    val tokenExpiresAtMs: Long,
    val intervalMinutes: Int,
    val geofenceLat: Double,
    val geofenceLng: Double,
    val geofenceRadiusM: Float,
)

/**
 * Schedules and tears down background address sampling:
 *  - a unique periodic WorkManager job that takes one fix per interval
 *    (WorkManager floor: 15 min; Doze may batch runs overnight, which still
 *    yields several fixes per night),
 *  - a geofence around the user's pin whose dwell/exit events are samples
 *    too (cheap, and survives Doze better than timed work),
 *  - an upload job with a network constraint for queued samples.
 * Survives app kill (WorkManager persists jobs); the geofence is re-added
 * after reboot by [AddressBootReceiver].
 */
internal object AddressSampling {
    private const val TAG = "TrueFaceAddress"
    const val WORK_PERIODIC = "trueface_address_periodic"
    const val WORK_NOW = "trueface_address_now"
    const val WORK_UPLOAD = "trueface_address_upload"
    private const val GEOFENCE_ID = "trueface_home"
    private const val GEOFENCE_REQUEST_CODE = 4910
    private const val LOITERING_MS = 10 * 60_000

    fun start(context: Context, cfg: AddressSamplingConfig) {
        val store = AddressSamplingStore(context)
        store.clearQueue()
        store.baseUrl = cfg.baseUrl
        store.token = cfg.token
        store.windowEndsAtMs = cfg.windowEndsAtMs
        store.tokenExpiresAtMs = cfg.tokenExpiresAtMs
        store.intervalMinutes = cfg.intervalMinutes.coerceAtLeast(15)
        store.geofenceLat = cfg.geofenceLat
        store.geofenceLng = cfg.geofenceLng
        store.geofenceRadiusM = cfg.geofenceRadiusM
        store.permissionRevokedReported = false
        store.state = AddressSamplingStore.STATE_SAMPLING

        schedulePeriodic(context, store.intervalMinutes, replace = true)
        registerGeofence(context)
        // First fix right away rather than one interval from now.
        WorkManager.getInstance(context).enqueueUniqueWork(
            WORK_NOW,
            ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<AddressSampleWorker>().build(),
        )
    }

    fun schedulePeriodic(context: Context, minutes: Int, replace: Boolean) {
        val request = PeriodicWorkRequestBuilder<AddressSampleWorker>(minutes.coerceAtLeast(15).toLong(), TimeUnit.MINUTES)
            .build()
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            WORK_PERIODIC,
            if (replace) ExistingPeriodicWorkPolicy.UPDATE else ExistingPeriodicWorkPolicy.KEEP,
            request,
        )
    }

    fun enqueueUpload(context: Context) {
        val request = OneTimeWorkRequestBuilder<AddressUploadWorker>()
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .setBackoffCriteria(androidx.work.BackoffPolicy.EXPONENTIAL, 5, TimeUnit.MINUTES)
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(WORK_UPLOAD, ExistingWorkPolicy.KEEP, request)
    }

    @SuppressLint("MissingPermission")
    fun registerGeofence(context: Context) {
        val store = AddressSamplingStore(context)
        if (store.state != AddressSamplingStore.STATE_SAMPLING || !hasBackgroundPermission(context)) return
        val remaining = store.windowEndsAtMs - System.currentTimeMillis()
        if (remaining <= 0) return
        val fence = Geofence.Builder()
            .setRequestId(GEOFENCE_ID)
            .setCircularRegion(store.geofenceLat, store.geofenceLng, store.geofenceRadiusM.coerceAtLeast(100f))
            .setExpirationDuration(remaining)
            .setLoiteringDelay(LOITERING_MS)
            .setTransitionTypes(Geofence.GEOFENCE_TRANSITION_DWELL or Geofence.GEOFENCE_TRANSITION_EXIT)
            .build()
        val request = GeofencingRequest.Builder()
            .setInitialTrigger(GeofencingRequest.INITIAL_TRIGGER_DWELL)
            .addGeofence(fence)
            .build()
        LocationServices.getGeofencingClient(context)
            .addGeofences(request, geofenceIntent(context))
            .addOnFailureListener { Log.w(TAG, "geofence not registered: ${it.message}") }
    }

    private fun geofenceIntent(context: Context): PendingIntent {
        val intent = Intent(context, GeofenceBroadcastReceiver::class.java)
        // Geofencing fills in the event extras, so the intent must be mutable on S+.
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
        return PendingIntent.getBroadcast(context, GEOFENCE_REQUEST_CODE, intent, flags)
    }

    /** Ends sampling: cancels jobs, removes the geofence and wipes the token and queue. */
    fun finish(context: Context, finalState: String) {
        val wm = WorkManager.getInstance(context)
        wm.cancelUniqueWork(WORK_PERIODIC)
        wm.cancelUniqueWork(WORK_NOW)
        wm.cancelUniqueWork(WORK_UPLOAD)
        runCatching { LocationServices.getGeofencingClient(context).removeGeofences(listOf(GEOFENCE_ID)) }
        AddressSamplingStore(context).wipe(finalState)
        Log.i(TAG, "address sampling finished: $finalState")
    }

    /** User/host-initiated stop: tells the server (best effort), then wipes. */
    fun stop(context: Context, onDone: () -> Unit) {
        val store = AddressSamplingStore(context)
        val token = store.token
        val base = store.baseUrl
        thread(name = "trueface-address-stop") {
            if (token != null && base != null) AddressUploader.postEvent(context, "stopped", token, base)
            finish(context, AddressSamplingStore.STATE_STOPPED)
            onDone()
        }
    }

    fun status(context: Context): Map<String, Any?> {
        val store = AddressSamplingStore(context)
        return mapOf(
            "state" to store.state,
            "windowEndsAtMs" to store.windowEndsAtMs,
            "pending" to store.pendingCount(),
            "lastUploadAtMs" to store.lastUploadAtMs,
            "intervalMinutes" to store.intervalMinutes,
        )
    }

    // --- permissions & samples ----------------------------------------------------

    fun hasForegroundPermission(context: Context): Boolean =
        granted(context, Manifest.permission.ACCESS_FINE_LOCATION) ||
            granted(context, Manifest.permission.ACCESS_COARSE_LOCATION)

    fun hasBackgroundPermission(context: Context): Boolean =
        hasForegroundPermission(context) &&
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
                granted(context, Manifest.permission.ACCESS_BACKGROUND_LOCATION))

    private fun granted(context: Context, permission: String) =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    fun permissionLevel(context: Context): String = when {
        hasBackgroundPermission(context) -> "always"
        hasForegroundPermission(context) -> "whenInUse"
        else -> "denied"
    }

    fun isMock(location: Location): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) location.isMock
        else @Suppress("DEPRECATION") location.isFromMockProvider

    fun sample(kind: String, location: Location?, fallbackLat: Double, fallbackLng: Double, source: String): JSONObject =
        JSONObject()
            .put("kind", kind)
            .put("lat", location?.latitude ?: fallbackLat)
            .put("lng", location?.longitude ?: fallbackLng)
            .put("accuracyM", if (location?.hasAccuracy() == true) location.accuracy.toDouble() else 100.0)
            .put("capturedAt", iso(location?.time?.takeIf { it > 0 } ?: System.currentTimeMillis()))
            .put("mock", location?.let { isMock(it) } ?: false)
            .put("source", source)

    fun iso(ms: Long): String =
        SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
            .apply { timeZone = TimeZone.getTimeZone("UTC") }
            .format(Date(ms))
}
