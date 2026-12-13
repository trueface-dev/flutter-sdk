package com.trueface.trueface_liveness.address

import android.annotation.SuppressLint
import android.content.Context
import android.location.Location
import android.os.Handler
import android.os.Looper
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result

/**
 * `address.*` calls on the `trueface_liveness` channel. Permission prompts
 * go through [requestPermission], provided by the plugin (it owns the
 * activity and the permission-result listener).
 */
internal class AddressMethodHandler(
    private val context: Context,
    private val requestPermission: (background: Boolean, onResult: (String) -> Unit) -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())

    fun handle(call: MethodCall, result: Result): Boolean {
        when (call.method) {
            "address.permissionStatus" -> result.success(AddressSampling.permissionLevel(context))
            "address.requestPermission" -> {
                val background = call.argument<Boolean>("background") ?: false
                requestPermission(background) { level -> result.success(level) }
            }
            "address.capturePin" -> capturePin(
                timeoutMs = (call.argument<Number>("timeoutMs") ?: 30_000).toLong(),
                desiredAccuracyM = (call.argument<Number>("desiredAccuracyM") ?: 50).toFloat(),
                result = result,
            )
            "address.start" -> {
                val cfg = try {
                    AddressSamplingConfig(
                        baseUrl = call.argument<String>("baseUrl")!!,
                        token = call.argument<String>("token")!!,
                        windowEndsAtMs = call.argument<Number>("windowEndsAtMs")!!.toLong(),
                        tokenExpiresAtMs = call.argument<Number>("tokenExpiresAtMs")!!.toLong(),
                        intervalMinutes = call.argument<Number>("intervalMinutes")!!.toInt(),
                        geofenceLat = call.argument<Number>("geofenceLat")!!.toDouble(),
                        geofenceLng = call.argument<Number>("geofenceLng")!!.toDouble(),
                        geofenceRadiusM = call.argument<Number>("geofenceRadiusM")!!.toFloat(),
                    )
                } catch (e: NullPointerException) {
                    result.error("platform_error", "Incomplete sampling configuration", null)
                    return true
                }
                AddressSampling.start(context, cfg)
                result.success(null)
            }
            "address.status" -> result.success(AddressSampling.status(context))
            "address.stop" -> AddressSampling.stop(context) { main.post { result.success(null) } }
            else -> return false
        }
        return true
    }

    /**
     * Streams high-accuracy fixes until one is within [desiredAccuracyM] or
     * [timeoutMs] passes, then returns the most accurate fix seen.
     */
    @SuppressLint("MissingPermission")
    private fun capturePin(timeoutMs: Long, desiredAccuracyM: Float, result: Result) {
        if (!AddressSampling.hasForegroundPermission(context)) {
            result.error("permission_denied", "Location permission is required", null)
            return
        }
        val client = LocationServices.getFusedLocationProviderClient(context)
        var best: Location? = null
        var finished = false
        lateinit var callback: LocationCallback

        fun finish() {
            if (finished) return
            finished = true
            client.removeLocationUpdates(callback)
            val loc = best
            if (loc == null) {
                result.error("location_unavailable", "Could not get a location fix. Is location turned on?", null)
            } else {
                result.success(
                    mapOf(
                        "lat" to loc.latitude,
                        "lng" to loc.longitude,
                        "accuracyM" to (if (loc.hasAccuracy()) loc.accuracy.toDouble() else 9999.0),
                        "mock" to AddressSampling.isMock(loc),
                        "capturedAtMs" to (if (loc.time > 0) loc.time else System.currentTimeMillis()),
                    ),
                )
            }
        }

        callback = object : LocationCallback() {
            override fun onLocationResult(r: LocationResult) {
                for (loc in r.locations) {
                    val current = best
                    if (current == null || (loc.hasAccuracy() && loc.accuracy < current.accuracy)) best = loc
                }
                val b = best
                if (b != null && b.hasAccuracy() && b.accuracy <= desiredAccuracyM) finish()
            }
        }
        val request = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 1000)
            .setWaitForAccurateLocation(true)
            .setDurationMillis(timeoutMs)
            .build()
        client.requestLocationUpdates(request, callback, Looper.getMainLooper())
            .addOnFailureListener {
                main.post {
                    if (!finished) {
                        finished = true
                        result.error("location_unavailable", it.message ?: "Location unavailable", null)
                    }
                }
            }
        main.postDelayed({ finish() }, timeoutMs)
    }
}
