package com.trueface.trueface_liveness

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import com.trueface.trueface_liveness.address.AddressMethodHandler
import com.trueface.trueface_liveness.address.AddressSampling
import androidx.core.app.ActivityCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry

/**
 * Entry point of the liveness detection plugin.
 *
 * Registers the [LivenessViewFactory] for the `com.trueface/trueface_liveness_view`
 * platform view and, via [ActivityAware], exposes the current [Activity] so
 * views can request the runtime camera permission.
 */
class TrueFaceLivenessPlugin :
    FlutterPlugin,
    ActivityAware,
    MethodCallHandler,
    PluginRegistry.RequestPermissionsResultListener {

    companion object {
        const val VIEW_TYPE = "com.trueface/trueface_liveness_view"
        private const val CAMERA_PERMISSION_REQUEST_CODE = 4907
        private const val LOCATION_PERMISSION_REQUEST_CODE = 4908
        private const val BACKGROUND_LOCATION_PERMISSION_REQUEST_CODE = 4909
    }

    private lateinit var channel: MethodChannel
    private var activityBinding: ActivityPluginBinding? = null
    private val pendingPermissionCallbacks = mutableListOf<(Boolean) -> Unit>()
    private val pendingLocationCallbacks = mutableListOf<(String) -> Unit>()
    private var addressHandler: AddressMethodHandler? = null
    private var appContext: android.content.Context? = null

    /** The activity the engine is currently attached to, if any. */
    val activity: Activity?
        get() = activityBinding?.activity

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "trueface_liveness")
        channel.setMethodCallHandler(this)
        appContext = flutterPluginBinding.applicationContext
        addressHandler = AddressMethodHandler(flutterPluginBinding.applicationContext, ::requestLocationPermission)
        flutterPluginBinding.platformViewRegistry.registerViewFactory(
            VIEW_TYPE,
            LivenessViewFactory(flutterPluginBinding.binaryMessenger, this),
        )
    }

    override fun onMethodCall(
        call: MethodCall,
        result: Result
    ) {
        if (addressHandler?.handle(call, result) == true) return
        if (call.method == "getPlatformVersion") {
            result.success("Android ${android.os.Build.VERSION.RELEASE}")
        } else {
            result.notImplemented()
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    // ---------------------------------------------------------------- Activity

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        detachActivity()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivity() {
        detachActivity()
    }

    private fun detachActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        // Without an activity a permission dialog can never resolve.
        val callbacks = pendingPermissionCallbacks.toList()
        pendingPermissionCallbacks.clear()
        callbacks.forEach { it(false) }
        val locationCallbacks = pendingLocationCallbacks.toList()
        pendingLocationCallbacks.clear()
        appContext?.let { ctx -> locationCallbacks.forEach { it(AddressSampling.permissionLevel(ctx)) } }
    }

    // -------------------------------------------------------------- Permission

    /**
     * Requests the runtime CAMERA permission from the attached activity and
     * reports the outcome to [onResult] (on the main thread). Reports `false`
     * immediately when no activity is attached.
     */
    fun requestCameraPermission(onResult: (Boolean) -> Unit) {
        val activity = this.activity
        if (activity == null) {
            onResult(false)
            return
        }
        if (ActivityCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            onResult(true)
            return
        }
        pendingPermissionCallbacks += onResult
        if (pendingPermissionCallbacks.size == 1) {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.CAMERA),
                CAMERA_PERMISSION_REQUEST_CODE,
            )
        }
    }

    /**
     * Location permission for address verification, reporting the resulting
     * level (`denied` | `whenInUse` | `always`). [background] asks for
     * ACCESS_BACKGROUND_LOCATION; Android 11+ shows the settings page for it.
     * The host app must declare ACCESS_BACKGROUND_LOCATION itself (the plugin
     * does not, so liveness-only apps never inherit it); without it the
     * request resolves immediately as `whenInUse`.
     */
    fun requestLocationPermission(background: Boolean, onResult: (String) -> Unit) {
        val activity = this.activity
        val ctx = appContext
        if (activity == null || ctx == null) {
            onResult(ctx?.let { AddressSampling.permissionLevel(it) } ?: "denied")
            return
        }
        val alreadyOk = if (background) AddressSampling.hasBackgroundPermission(ctx) else AddressSampling.hasForegroundPermission(ctx)
        if (alreadyOk) {
            onResult(AddressSampling.permissionLevel(ctx))
            return
        }
        val (permissions, code) = if (background && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            if (!declaresPermission(ctx, Manifest.permission.ACCESS_BACKGROUND_LOCATION)) {
                Log.w("TrueFaceAddress", "ACCESS_BACKGROUND_LOCATION is not declared in the app manifest")
                onResult(AddressSampling.permissionLevel(ctx))
                return
            }
            arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION) to BACKGROUND_LOCATION_PERMISSION_REQUEST_CODE
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION) to
                LOCATION_PERMISSION_REQUEST_CODE
        }
        pendingLocationCallbacks += onResult
        if (pendingLocationCallbacks.size == 1) ActivityCompat.requestPermissions(activity, permissions, code)
    }

    private fun declaresPermission(ctx: android.content.Context, permission: String): Boolean = try {
        val info = ctx.packageManager.getPackageInfo(ctx.packageName, PackageManager.GET_PERMISSIONS)
        info.requestedPermissions?.contains(permission) == true
    } catch (e: PackageManager.NameNotFoundException) {
        false
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode == LOCATION_PERMISSION_REQUEST_CODE || requestCode == BACKGROUND_LOCATION_PERMISSION_REQUEST_CODE) {
            val level = appContext?.let { AddressSampling.permissionLevel(it) } ?: "denied"
            if (level == "always") appContext?.let { AddressSampling.registerGeofence(it) }
            val callbacks = pendingLocationCallbacks.toList()
            pendingLocationCallbacks.clear()
            callbacks.forEach { it(level) }
            return true
        }
        if (requestCode != CAMERA_PERMISSION_REQUEST_CODE) return false
        val granted =
            grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val callbacks = pendingPermissionCallbacks.toList()
        pendingPermissionCallbacks.clear()
        callbacks.forEach { it(granted) }
        return true
    }
}
