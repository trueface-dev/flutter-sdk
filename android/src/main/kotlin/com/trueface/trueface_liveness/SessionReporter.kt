package com.trueface.trueface_liveness

import android.os.Build
import java.io.IOException
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONObject

/**
 * Tells the backend how far the user got, so sessions that are never submitted
 * can be explained. Best effort: failures are ignored and nothing waits for it.
 */
internal class SessionReporter(
    backendUrl: String,
    verificationId: String,
    private val publicKey: String,
    private val clientSecret: String,
) {
    private val url = "${backendUrl.trimEnd('/')}/v1/sessions/$verificationId/events"
    private var ended = false

    /** One of: opened, camera_ready, challenges_started, uploading. */
    @Synchronized
    fun step(step: String) {
        if (!ended) send("step", step)
    }

    /** The session ended without being submitted. Only the first reason counts. */
    @Synchronized
    fun exit(reason: String) {
        if (ended) return
        ended = true
        send("reason", reason)
    }

    @Synchronized
    fun submitted() {
        ended = true
    }

    private fun send(key: String, value: String) {
        try {
            val body = JSONObject()
                .put(key, value)
                .put("deviceOs", "android")
                .put("deviceModel", Build.MODEL)
                .put("osVersion", Build.VERSION.RELEASE)
                .put("sdkVersion", "flutter/${TrueFaceFlutterPlugin.VERSION} ${dev.trueface.liveness.TrueFaceSdk.USER_AGENT}")
                .toString()
                .toRequestBody("application/json".toMediaType())
            val request = Request.Builder()
                .url(url)
                .post(body)
                .addHeader("x-public-key", publicKey)
                .addHeader("x-client-secret", clientSecret)
                .build()
            client.newCall(request).enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) = Unit
                override fun onResponse(call: Call, response: Response) = response.close()
            })
        } catch (_: Exception) {
            // A bad URL or header must not stop the check itself.
        }
    }

    private companion object {
        val client: OkHttpClient by lazy {
            OkHttpClient.Builder().callTimeout(15, TimeUnit.SECONDS).build()
        }
    }
}
