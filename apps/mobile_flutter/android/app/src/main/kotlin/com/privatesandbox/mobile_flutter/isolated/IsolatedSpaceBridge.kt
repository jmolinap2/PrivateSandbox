package com.privatesandbox.mobile_flutter.isolated

import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.LauncherActivityInfo
import android.content.pm.LauncherApps
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.os.Process
import android.os.UserHandle
import android.util.Log
import androidx.activity.result.ActivityResult
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

private const val CHANNEL = "privatesandbox.app/isolated_space"
private const val TAG = "PrivateSandboxIsolated"
private const val PREFS = "isolated_space"
private const val PREF_FROZEN = "frozen_packages"

/**
 * Personal-side half of "Apps aisladas" (see [IsolatedSpace]). Must be
 * constructed in the activity's onCreate, before it is STARTED, because it
 * registers activity-result launchers.
 */
class IsolatedSpaceBridge(private val activity: FragmentActivity) {
    private var pendingResult: MethodChannel.Result? = null
    private var pendingOnOk: (() -> Unit)? = null

    private val launcher: ActivityResultLauncher<Intent> =
        activity.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { r: ActivityResult ->
            val result = pendingResult
            val onOk = pendingOnOk
            pendingResult = null
            pendingOnOk = null
            val error = r.data?.getStringExtra(IsolatedSpace.EXTRA_ERROR)
            if (r.resultCode == Activity.RESULT_OK) {
                onOk?.invoke()
                result?.success(true)
            } else if (error != null) {
                result?.error("isolated_space_error", error, null)
            } else {
                // Cancelled by the user.
                result?.success(false)
            }
        }

    private val apkPicker: ActivityResultLauncher<Array<String>> =
        activity.registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> ->
            val result = pendingResult
            pendingResult = null
            if (result != null) {
                if (uris.isEmpty()) result.success(false) else installApks(uris, result)
            }
        }

    private val launcherApps get() = activity.getSystemService(Context.LAUNCHER_APPS_SERVICE) as LauncherApps
    private val prefs get() = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (e: Exception) {
                Log.e(TAG, "${call.method} failed", e)
                result.error("isolated_space_error", e.message, null)
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "createSpace" -> createSpace(result)
            "listPersonalApps" -> background(result) { listApps(Process.myUserHandle(), personal = true) }
            "listClones" -> background(result) { listClones() }
            "cloneApp" -> cloneApp(call.requirePackage(), result)
            "importApk" -> pickApk(result)
            "removeClone" -> {
                val pkg = call.requirePackage()
                sendCommand(IsolatedSpace.ACTION_REMOVE, listOf(pkg), result) { setFrozenLocally(listOf(pkg), false) }
            }
            "setFrozen" -> {
                val packages = call.argument<List<String>>("packages").orEmpty()
                val frozen = call.argument<Boolean>("frozen") ?: true
                sendCommand(IsolatedSpace.ACTION_FREEZE, packages, result, frozen) {
                    setFrozenLocally(packages, frozen)
                }
            }
            "launchClone" -> result.success(launchClone(call.requirePackage()))
            else -> result.notImplemented()
        }
    }

    private fun MethodCall.requirePackage(): String =
        argument<String>("package")?.takeIf { it.isNotBlank() }
            ?: throw IllegalArgumentException("package is required")

    /** Our own work profile: the other profile this same app is installed in. */
    private fun spaceUser(): UserHandle? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return null
        val crossProfile = activity.getSystemService(android.content.pm.CrossProfileApps::class.java)
        return crossProfile?.targetUserProfiles?.firstOrNull()
    }

    private fun status(): Map<String, Any> {
        val pm = activity.packageManager
        val dpm = IsolatedSpace.dpm(activity)
        val supported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            pm.hasSystemFeature(PackageManager.FEATURE_MANAGED_USERS)
        val hasSpace = spaceUser() != null
        return mapOf(
            "supported" to supported,
            "hasSpace" to hasSpace,
            "canCreate" to (supported && !hasSpace &&
                dpm.isProvisioningAllowed(DevicePolicyManager.ACTION_PROVISION_MANAGED_PROFILE)),
        )
    }

    private fun createSpace(result: MethodChannel.Result) {
        if (pendingResult != null) {
            result.error("busy", "Hay otra operación en curso", null)
            return
        }
        val intent = Intent(DevicePolicyManager.ACTION_PROVISION_MANAGED_PROFILE).putExtra(
            DevicePolicyManager.EXTRA_PROVISIONING_DEVICE_ADMIN_COMPONENT_NAME,
            IsolatedSpace.admin(activity),
        )
        launch(intent, result)
    }

    private fun cloneApp(pkg: String, result: MethodChannel.Result) {
        if (!readyForCommand(result)) return
        val info = activity.packageManager.getApplicationInfo(pkg, 0)
        // A split app (most Play Store installs) is several APK files.
        val apks = listOf(info.sourceDir) + info.splitSourceDirs?.toList().orEmpty()
        val intent = command(IsolatedSpace.ACTION_CLONE, listOf(pkg))
            .putExtra(IsolatedSpace.EXTRA_IS_SYSTEM, (info.flags and ApplicationInfo.FLAG_SYSTEM) != 0)
            .putStringArrayListExtra(IsolatedSpace.EXTRA_APK_PATHS, ArrayList(apks))
        launch(intent, result)
    }

    private fun pickApk(result: MethodChannel.Result) {
        if (!readyForCommand(result)) return
        pendingResult = result
        try {
            // Some file managers label APKs as a generic binary.
            apkPicker.launch(arrayOf("application/vnd.android.package-archive", "application/octet-stream"))
        } catch (e: ActivityNotFoundException) {
            pendingResult = null
            result.error("unavailable", "No hay un explorador de archivos disponible", null)
        }
    }

    private fun installApks(uris: List<Uri>, result: MethodChannel.Result) {
        val clip = ClipData.newRawUri("apk", uris.first())
        uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
        val intent = command(IsolatedSpace.ACTION_INSTALL_APK, emptyList())
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        intent.clipData = clip
        launch(intent, result)
    }

    /** Reports why a command can't be sent right now, if it can't. */
    private fun readyForCommand(result: MethodChannel.Result): Boolean {
        if (spaceUser() == null) {
            result.error("no_space", "El espacio aislado no existe", null)
            return false
        }
        if (pendingResult != null) {
            result.error("busy", "Hay otra operación en curso", null)
            return false
        }
        return true
    }

    private fun command(action: String, packages: List<String>): Intent =
        Intent(action)
            .addCategory(Intent.CATEGORY_DEFAULT)
            .putStringArrayListExtra(IsolatedSpace.EXTRA_PACKAGES, ArrayList(packages))

    private fun sendCommand(
        action: String,
        packages: List<String>,
        result: MethodChannel.Result,
        frozen: Boolean? = null,
        onOk: (() -> Unit)? = null,
    ) {
        if (packages.isEmpty()) {
            result.success(true)
            return
        }
        if (!readyForCommand(result)) return
        val intent = command(action, packages)
        if (frozen != null) intent.putExtra(IsolatedSpace.EXTRA_FROZEN, frozen)
        launch(intent, result, onOk)
    }

    private fun launch(intent: Intent, result: MethodChannel.Result, onOk: (() -> Unit)? = null) {
        pendingResult = result
        pendingOnOk = onOk
        try {
            launcher.launch(intent)
        } catch (e: ActivityNotFoundException) {
            pendingResult = null
            pendingOnOk = null
            result.error("unavailable", "El espacio aislado no responde a esta operación", null)
        }
    }

    private fun listClones(): List<Map<String, Any?>> {
        val user = spaceUser() ?: return emptyList()
        val visible = listApps(user, personal = false)
        val visiblePackages = visible.map { it["package"] as String }.toSet()
        // Frozen (hidden) apps vanish from LauncherApps, so they're tracked
        // here when frozen; label/icon come from the personal copy.
        val frozen = frozenLocally().filter { it !in visiblePackages }.map { pkg ->
            val pm = activity.packageManager
            val info = try {
                pm.getApplicationInfo(pkg, 0)
            } catch (_: PackageManager.NameNotFoundException) {
                null
            }
            mapOf(
                "package" to pkg,
                "label" to (info?.let { pm.getApplicationLabel(it).toString() } ?: pkg),
                "icon" to info?.let { pngOf(pm.getApplicationIcon(it)) },
                "frozen" to true,
            )
        }
        return (visible + frozen).sortedBy { (it["label"] as String).lowercase() }
    }

    private fun listApps(user: UserHandle, personal: Boolean): List<Map<String, Any?>> {
        val seen = mutableSetOf<String>()
        val out = mutableListOf<Map<String, Any?>>()
        for (info: LauncherActivityInfo in launcherApps.getActivityList(null, user)) {
            val pkg = info.componentName.packageName
            if (pkg == activity.packageName || !seen.add(pkg)) continue
            out += mapOf(
                "package" to pkg,
                "label" to info.label.toString(),
                "icon" to pngOf(info.getIcon(0)),
                "frozen" to false,
            )
        }
        return if (personal) out.sortedBy { (it["label"] as String).lowercase() } else out
    }

    private fun launchClone(pkg: String): Boolean {
        val user = spaceUser() ?: return false
        val target = launcherApps.getActivityList(pkg, user).firstOrNull() ?: return false
        launcherApps.startMainActivity(target.componentName, user, null, null)
        return true
    }

    private fun frozenLocally(): Set<String> = prefs.getStringSet(PREF_FROZEN, emptySet()).orEmpty()

    private fun setFrozenLocally(packages: List<String>, frozen: Boolean) {
        val updated = frozenLocally().toMutableSet()
        if (frozen) updated.addAll(packages) else updated.removeAll(packages.toSet())
        prefs.edit().putStringSet(PREF_FROZEN, updated).apply()
    }

    private fun pngOf(drawable: Drawable, size: Int = 96): ByteArray {
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(canvas)
        val stream = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
        return stream.toByteArray()
    }

    private fun <T> background(result: MethodChannel.Result, block: () -> T) {
        Thread {
            try {
                val value = block()
                activity.runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                Log.e(TAG, "background isolated-space call failed", e)
                activity.runOnUiThread { result.error("isolated_space_error", e.message, null) }
            }
        }.start()
    }
}
