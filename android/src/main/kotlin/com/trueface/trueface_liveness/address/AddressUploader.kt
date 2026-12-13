package com.trueface.trueface_liveness.address

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * Uploads queued samples with the sampling token. Call from a background
 * thread (WorkManager workers). Server contract:
 *  - 200: `{accepted, rejected, active, schedule:{intervalMinutes}}`
 *  - 401 / 410: the token is unknown, expired or the check is decided →
 *    stop sampling and wipe local state.
 */
internal object AddressUploader {
    private const val TAG = "TrueFaceAddress"
    private const val BATCH = 100
    private const val MAX_BATCHES_PER_RUN = 20

    enum class Result { OK, RETRY, STOPPED }

    fun flush(context: Context): Result {
        val store = AddressSamplingStore(context)
        val token = store.token ?: return Result.STOPPED
        val base = store.baseUrl ?: return Result.STOPPED
        var serverInactive = false
        repeat(MAX_BATCHES_PER_RUN) {
            val lines = store.peek(BATCH)
            if (lines.isEmpty()) return done(context, serverInactive)
            val samples = JSONArray()
            lines.forEach { line -> runCatching { samples.put(JSONObject(line)) } }
            val (code, body) = try {
                request("POST", "$base/v1/address-sampling/samples", token, JSONObject().put("samples", samples))
            } catch (e: IOException) {
                Log.d(TAG, "upload deferred: ${e.message}")
                return Result.RETRY
            }
            when {
                code in 200..299 -> {
                    store.drop(lines.size)
                    store.lastUploadAtMs = System.currentTimeMillis()
                    if (!applyServerState(context, store, body)) serverInactive = true
                }
                code == 401 || code == 410 -> {
                    Log.i(TAG, "sampling ended by server ($code)")
                    AddressSampling.finish(context, AddressSamplingStore.STATE_COMPLETED)
                    return Result.STOPPED
                }
                // A batch the server can never accept would block the queue forever.
                code == 400 || code == 422 -> {
                    Log.w(TAG, "dropping rejected batch ($code): $body")
                    store.drop(lines.size)
                }
                else -> return Result.RETRY
            }
        }
        return if (store.pendingCount() == 0) done(context, serverInactive) else Result.RETRY
    }

    /** Queue drained: stop sampling if the server said the window is over. */
    private fun done(context: Context, serverInactive: Boolean): Result {
        if (!serverInactive) return Result.OK
        AddressSampling.finish(context, AddressSamplingStore.STATE_COMPLETED)
        return Result.STOPPED
    }

    /** Best-effort lifecycle event (`permission_revoked`, `permission_restored`, `stopped`). */
    fun postEvent(context: Context, type: String, token: String? = null, baseUrl: String? = null): Boolean {
        val store = AddressSamplingStore(context)
        val t = token ?: store.token ?: return false
        val base = baseUrl ?: store.baseUrl ?: return false
        return try {
            val (code, _) = request("POST", "$base/v1/address-sampling/events", t, JSONObject().put("type", type))
            code in 200..299
        } catch (e: IOException) {
            false
        }
    }

    /** Applies the server's schedule; returns false when it says sampling is over. */
    private fun applyServerState(context: Context, store: AddressSamplingStore, body: String): Boolean {
        val json = runCatching { JSONObject(body) }.getOrNull() ?: return true
        if (json.has("active") && !json.optBoolean("active", true)) return false
        val interval = json.optJSONObject("schedule")?.optInt("intervalMinutes", 0) ?: 0
        if (interval >= 15 && interval != store.intervalMinutes) {
            store.intervalMinutes = interval
            AddressSampling.schedulePeriodic(context, interval, replace = true)
        }
        return true
    }

    private fun request(method: String, url: String, token: String, body: JSONObject?): Pair<Int, String> {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 15_000
            readTimeout = 30_000
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("Accept", "application/json")
            if (body != null) {
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
        }
        try {
            if (body != null) conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.bufferedReader()?.use { it.readText() } ?: ""
            return code to text
        } finally {
            conn.disconnect()
        }
    }
}
