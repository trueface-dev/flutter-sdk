package com.trueface.trueface_liveness.address

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Persistent state of background address sampling: config in private
 * SharedPreferences (the sampling token encrypted with an Android Keystore
 * AES-GCM key) and pending samples in a JSON-lines queue under
 * `noBackupFilesDir`, so neither is included in cloud backups.
 */
internal class AddressSamplingStore(context: Context) {
    private val appContext = context.applicationContext
    private val prefs: SharedPreferences =
        appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private val queueFile = File(appContext.noBackupFilesDir, QUEUE_FILE)

    var token: String?
        get() = prefs.getString(KEY_TOKEN, null)?.let { runCatching { TokenCipher.decrypt(it) }.getOrNull() }
        set(value) = prefs.edit().apply {
            if (value == null) remove(KEY_TOKEN) else putString(KEY_TOKEN, TokenCipher.encrypt(value))
        }.apply()

    var baseUrl: String?
        get() = prefs.getString("baseUrl", null)
        set(v) = prefs.edit().putString("baseUrl", v).apply()

    var state: String
        get() = prefs.getString("state", STATE_IDLE) ?: STATE_IDLE
        set(v) = prefs.edit().putString("state", v).apply()

    var windowEndsAtMs: Long
        get() = prefs.getLong("windowEndsAtMs", 0)
        set(v) = prefs.edit().putLong("windowEndsAtMs", v).apply()

    var tokenExpiresAtMs: Long
        get() = prefs.getLong("tokenExpiresAtMs", 0)
        set(v) = prefs.edit().putLong("tokenExpiresAtMs", v).apply()

    var intervalMinutes: Int
        get() = prefs.getInt("intervalMinutes", 60)
        set(v) = prefs.edit().putInt("intervalMinutes", v).apply()

    var geofenceLat: Double
        get() = java.lang.Double.longBitsToDouble(prefs.getLong("geofenceLat", 0))
        set(v) = prefs.edit().putLong("geofenceLat", java.lang.Double.doubleToRawLongBits(v)).apply()

    var geofenceLng: Double
        get() = java.lang.Double.longBitsToDouble(prefs.getLong("geofenceLng", 0))
        set(v) = prefs.edit().putLong("geofenceLng", java.lang.Double.doubleToRawLongBits(v)).apply()

    var geofenceRadiusM: Float
        get() = prefs.getFloat("geofenceRadiusM", 150f)
        set(v) = prefs.edit().putFloat("geofenceRadiusM", v).apply()

    var lastUploadAtMs: Long
        get() = prefs.getLong("lastUploadAtMs", 0)
        set(v) = prefs.edit().putLong("lastUploadAtMs", v).apply()

    /** We told the server permission is gone; tell it again when it comes back. */
    var permissionRevokedReported: Boolean
        get() = prefs.getBoolean("permissionRevokedReported", false)
        set(v) = prefs.edit().putBoolean("permissionRevokedReported", v).apply()

    // --- queue -------------------------------------------------------------------

    fun append(sample: JSONObject) = synchronized(LOCK) {
        queueFile.appendText(sample.toString() + "\n")
        // Offline for days: keep the newest MAX_QUEUE samples.
        val lines = readLines()
        if (lines.size > MAX_QUEUE) writeLines(lines.takeLast(MAX_QUEUE))
    }

    fun peek(n: Int): List<String> = synchronized(LOCK) { readLines().take(n) }

    fun drop(n: Int) = synchronized(LOCK) { writeLines(readLines().drop(n)) }

    fun pendingCount(): Int = synchronized(LOCK) { readLines().size }

    fun clearQueue() = synchronized(LOCK) { queueFile.delete() }

    /** Forgets everything except the terminal [state]. */
    fun wipe(finalState: String) {
        clearQueue()
        prefs.edit().clear().putString("state", finalState).apply()
        runCatching { TokenCipher.deleteKey() }
    }

    private fun readLines(): List<String> =
        if (queueFile.exists()) queueFile.readLines().filter { it.isNotBlank() } else emptyList()

    private fun writeLines(lines: List<String>) {
        if (lines.isEmpty()) {
            queueFile.delete()
            return
        }
        val tmp = File(queueFile.parentFile, "$QUEUE_FILE.tmp")
        tmp.writeText(lines.joinToString("\n", postfix = "\n"))
        tmp.renameTo(queueFile)
    }

    companion object {
        const val STATE_IDLE = "idle"
        const val STATE_SAMPLING = "sampling"
        const val STATE_COMPLETED = "completed"
        const val STATE_STOPPED = "stopped"

        private const val PREFS = "trueface_address_sampling"
        private const val KEY_TOKEN = "token_enc"
        private const val QUEUE_FILE = "trueface_address_queue.jsonl"
        private const val MAX_QUEUE = 2000
        private val LOCK = Any()
    }
}

/** AES-256-GCM with a non-exportable Android Keystore key; output is base64(iv ‖ ciphertext). */
private object TokenCipher {
    private const val ALIAS = "trueface_address_token_key"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    fun encrypt(plain: String): String {
        val cipher = Cipher.getInstance(TRANSFORMATION).apply { init(Cipher.ENCRYPT_MODE, key()) }
        val ct = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(cipher.iv + ct, Base64.NO_WRAP)
    }

    fun decrypt(encoded: String): String {
        val bytes = Base64.decode(encoded, Base64.NO_WRAP)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
        return String(cipher.doFinal(bytes, 12, bytes.size - 12), Charsets.UTF_8)
    }

    fun deleteKey() {
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(ALIAS)
    }
}
