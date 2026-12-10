package com.privatesandbox.mobile_flutter.privacy

import android.Manifest
import android.content.ComponentName
import android.content.pm.PackageManager
import android.util.Log
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

private const val CHANNEL = "privatesandbox.app/privacy"
private const val TAG = "PrivateSandboxPrivacy"

// Launcher entries declared as activity-aliases in the manifest.
private const val LAUNCHER_DEFAULT = "com.privatesandbox.mobile_flutter.LauncherDefault"
private const val LAUNCHER_CALCULATOR = "com.privatesandbox.mobile_flutter.LauncherCalculator"

/**
 * The calculator disguise and the intruder camera. Must be constructed in the
 * activity's onCreate because it registers a permission launcher.
 */
class PrivacyBridge(private val activity: FragmentActivity) {
    private var permissionResult: MethodChannel.Result? = null

    private val cameraPermission: ActivityResultLauncher<String> =
        activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted: Boolean ->
            permissionResult?.success(granted)
            permissionResult = null
        }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "setDisguise" -> {
                        setDisguise(call.argument<Boolean>("enabled") ?: false)
                        result.success(true)
                    }
                    "requestCameraPermission" -> requestCameraPermission(result)
                    "captureIntruderPhoto" -> IntruderCamera(activity).capture { photo -> result.success(photo) }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                Log.e(TAG, "${call.method} failed", e)
                result.error("privacy_error", e.message, null)
            }
        }
    }

    /** Swaps which launcher entry exists: PrivateSandbox or "Calculadora". */
    private fun setDisguise(enabled: Boolean) {
        val show = if (enabled) LAUNCHER_CALCULATOR else LAUNCHER_DEFAULT
        val hide = if (enabled) LAUNCHER_DEFAULT else LAUNCHER_CALCULATOR
        // Enable first, so there is never a moment without any icon.
        setLauncher(show, PackageManager.COMPONENT_ENABLED_STATE_ENABLED)
        setLauncher(hide, PackageManager.COMPONENT_ENABLED_STATE_DISABLED)
    }

    private fun setLauncher(name: String, state: Int) {
        activity.packageManager.setComponentEnabledSetting(
            ComponentName(activity.packageName, name),
            state,
            PackageManager.DONT_KILL_APP,
        )
    }

    private fun requestCameraPermission(result: MethodChannel.Result) {
        if (activity.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        if (permissionResult != null) {
            result.success(false)
            return
        }
        permissionResult = result
        cameraPermission.launch(Manifest.permission.CAMERA)
    }
}
