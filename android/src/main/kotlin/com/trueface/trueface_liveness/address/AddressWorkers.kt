package com.trueface.trueface_liveness.address

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.location.Location
import android.util.Log
import androidx.work.Worker
import androidx.work.WorkerParameters
import com.google.android.gms.location.CurrentLocationRequest
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingEvent
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import com.google.android.gms.tasks.Tasks
import java.util.concurrent.TimeUnit

private const val TAG = "TrueFaceAddress"

/**
 * One periodic run: take a fix, queue it, upload the queue. Runs on a
 * WorkManager background thread, so blocking calls are fine here.
 */
internal class AddressSampleWorker(context: Context, params: WorkerParameters) : Worker(context, params) {

    override fun doWork(): Result {
        val ctx = applicationContext
        val store = AddressSamplingStore(ctx)
        if (store.state != AddressSamplingStore.STATE_SAMPLING) {
            AddressSampling.finish(ctx, store.state)
            return Result.success()
        }
        val now = System.currentTimeMillis()
        if (store.tokenExpiresAtMs in 1 until now) {
            AddressSampling.finish(ctx, AddressSamplingStore.STATE_COMPLETED)
            return Result.success()
        }
        if (now > store.windowEndsAtMs) {
            // Window over: only drain what is left.
            if (AddressUploader.flush(ctx) == AddressUploader.Result.RETRY) AddressSampling.enqueueUpload(ctx)
            return Result.success()
        }

        if (!AddressSampling.hasForegroundPermission(ctx)) {
            if (!store.permissionRevokedReported && AddressUploader.postEvent(ctx, "permission_revoked")) {
                store.permissionRevokedReported = true
            }
            return Result.success() // keep the schedule: the user may turn it back on
        }
        if (store.permissionRevokedReported && AddressUploader.postEvent(ctx, "permission_restored")) {
            store.permissionRevokedReported = false
            AddressSampling.registerGeofence(ctx)
        }

        currentLocation(ctx)?.let { store.append(AddressSampling.sample("point", it, 0.0, 0.0, "workmanager")) }

        if (AddressUploader.flush(ctx) == AddressUploader.Result.RETRY) AddressSampling.enqueueUpload(ctx)
        return Result.success()
    }

    @SuppressLint("MissingPermission")
    private fun currentLocation(ctx: Context): Location? = try {
        val request = CurrentLocationRequest.Builder()
            .setPriority(Priority.PRIORITY_BALANCED_POWER_ACCURACY)
            .setDurationMillis(30_000)
            .setMaxUpdateAgeMillis(5 * 60_000)
            .build()
        Tasks.await(LocationServices.getFusedLocationProviderClient(ctx).getCurrentLocation(request, null), 45, TimeUnit.SECONDS)
    } catch (e: Exception) {
        Log.d(TAG, "no fix this run: ${e.message}")
        null
    }
}

/** Uploads the queue once the network is back. */
internal class AddressUploadWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result = when (AddressUploader.flush(applicationContext)) {
        AddressUploader.Result.RETRY -> Result.retry()
        else -> Result.success()
    }
}

/** Dwell / exit of the geofence around the user's pin. */
class GeofenceBroadcastReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val event = GeofencingEvent.fromIntent(intent) ?: return
        if (event.hasError()) {
            Log.w(TAG, "geofence error ${event.errorCode}")
            return
        }
        val source = when (event.geofenceTransition) {
            Geofence.GEOFENCE_TRANSITION_DWELL -> "dwell"
            Geofence.GEOFENCE_TRANSITION_ENTER -> "enter"
            Geofence.GEOFENCE_TRANSITION_EXIT -> "exit"
            else -> return
        }
        val store = AddressSamplingStore(context)
        if (store.state != AddressSamplingStore.STATE_SAMPLING) return
        store.append(AddressSampling.sample("geofence", event.triggeringLocation, store.geofenceLat, store.geofenceLng, source))
        AddressSampling.enqueueUpload(context)
    }
}

/** Geofences do not survive a reboot or an app update; WorkManager jobs do. */
class AddressBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> {
                if (AddressSamplingStore(context).state == AddressSamplingStore.STATE_SAMPLING) {
                    AddressSampling.registerGeofence(context)
                    AddressSampling.schedulePeriodic(context, AddressSamplingStore(context).intervalMinutes, replace = false)
                }
            }
        }
    }
}
