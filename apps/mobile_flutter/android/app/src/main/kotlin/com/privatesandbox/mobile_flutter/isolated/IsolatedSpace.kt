package com.privatesandbox.mobile_flutter.isolated

import android.app.Activity
import android.app.admin.DeviceAdminReceiver
import android.app.admin.DevicePolicyManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.util.Log

/**
 * "Apps aisladas": PrivateSandbox can own an Android work profile and clone
 * apps the user already has into it, the same mechanism Shelter/Island use.
 * Cloned apps run as a separate Android user: their own data, accounts and
 * storage, invisible to the personal copies.
 *
 * Two copies of this APK cooperate:
 *  - Personal copy (the normal UI): requests provisioning, lists/launches
 *    clones through LauncherApps, and sends commands.
 *  - Profile copy (profile owner, no UI): receives those commands through a
 *    cross-profile intent filter and performs the profile-owner calls.
 */
object IsolatedSpace {
    private const val TAG = "PrivateSandboxIsolated"

    const val ACTION_CLONE = "com.privatesandbox.isolated.CLONE"
    const val ACTION_REMOVE = "com.privatesandbox.isolated.REMOVE"
    const val ACTION_FREEZE = "com.privatesandbox.isolated.FREEZE"
    const val ACTION_INSTALL_APK = "com.privatesandbox.isolated.INSTALL_APK"
    const val ACTION_OPEN = "com.privatesandbox.isolated.OPEN"
    const val ACTION_HIDE_ALL = "com.privatesandbox.isolated.HIDE_ALL"
    const val ACTION_SET_HIDDEN_MODE = "com.privatesandbox.isolated.SET_HIDDEN_MODE"
    const val EXTRA_PACKAGES = "packages"
    const val EXTRA_FROZEN = "frozen"
    const val EXTRA_IS_SYSTEM = "is_system"
    const val EXTRA_APK_PATHS = "apk_paths"
    const val EXTRA_ERROR = "error"
    const val EXTRA_HIDDEN = "hidden"
    const val EXTRA_PACKAGE = "package"
    const val EXTRA_LABEL = "label"
    const val EXTRA_ICON = "icon"

    fun admin(context: Context) = ComponentName(context, IsolatedSpaceAdminReceiver::class.java)

    fun dpm(context: Context) =
        context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager

    fun isProfileOwnerHere(context: Context) = dpm(context).isProfileOwnerApp(context.packageName)

    /** No PrivateSandbox icon (with an empty vault) in the work profile. */
    fun disableLaunchers(context: Context) {
        listOf("MainActivity", "LauncherDefault", "LauncherCalculator").forEach { name ->
            context.packageManager.setComponentEnabledSetting(
                ComponentName(context.packageName, "com.privatesandbox.mobile_flutter.$name"),
                PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                PackageManager.DONT_KILL_APP,
            )
        }
    }

    /**
     * Runs inside the profile once provisioning finishes, and again after
     * every app update so that setup fixes reach spaces that already exist.
     * Idempotent: provisioning may reach it through more than one path,
     * depending on the Android version.
     */
    fun finishProfileSetup(context: Context) {
        if (!isProfileOwnerHere(context)) return
        val dpm = dpm(context)
        val admin = admin(context)
        try {
            dpm.setProfileName(admin, "PrivateSandbox")
            // Lets the personal copy reach the command activity in here.
            val filter = IntentFilter().apply {
                addAction(ACTION_CLONE)
                addAction(ACTION_REMOVE)
                addAction(ACTION_FREEZE)
                addAction(ACTION_INSTALL_APK)
                addAction(ACTION_OPEN)
                addAction(ACTION_HIDE_ALL)
                addAction(ACTION_SET_HIDDEN_MODE)
                addCategory(Intent.CATEGORY_DEFAULT)
            }
            // The flag names who is being reached: "managed can access
            // parent['s intents]" means an intent sent from the personal side
            // resolves in here. Cleared first so a re-run replaces whatever an
            // earlier version registered.
            dpm.clearCrossProfileIntentFilters(admin)
            dpm.addCrossProfileIntentFilter(admin, filter, DevicePolicyManager.FLAG_MANAGED_CAN_ACCESS_PARENT)

            val pm = context.packageManager
            // The command entry point only exists in the profile copy; in the
            // personal copy it stays disabled so the cross-profile forwarder
            // is the only match for those actions.
            pm.setComponentEnabledSetting(
                // Manifest names follow the namespace, not the applicationId,
                // and aren't touched by R8 — so spell it out.
                ComponentName(context.packageName, "com.privatesandbox.mobile_flutter.isolated.IsolatedSpaceCommandAlias"),
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP,
            )
            disableLaunchers(context)
            dpm.setProfileEnabled(admin)
            if (IsolatedSpaceHiding.isEnabled(context)) IsolatedSpaceHiding.hideAll(context)
        } catch (e: Exception) {
            Log.e(TAG, "finishProfileSetup failed", e)
        }
    }
}

/**
 * Re-applies the profile setup when the app is updated. Android delivers this
 * to each profile the app is installed in; outside our work profile
 * [IsolatedSpace.finishProfileSetup] does nothing.
 */
class IsolatedSpaceUpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            IsolatedSpace.finishProfileSetup(context)
        }
    }
}

class IsolatedSpaceAdminReceiver : DeviceAdminReceiver() {
    override fun onProfileProvisioningComplete(context: Context, intent: Intent) {
        IsolatedSpace.finishProfileSetup(context)
    }
}

/**
 * Provisioning handshake required from DPCs on Android 10+/12+: tells the
 * system we want a managed profile, and confirms policy compliance (where
 * the profile is finished off).
 */
class IsolatedSpaceProvisioningActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setResult(RESULT_CANCELED)
        val action = intent?.action
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            action == DevicePolicyManager.ACTION_GET_PROVISIONING_MODE
        ) {
            setResult(
                RESULT_OK,
                Intent().putExtra(
                    DevicePolicyManager.EXTRA_PROVISIONING_MODE,
                    DevicePolicyManager.PROVISIONING_MODE_MANAGED_PROFILE,
                ),
            )
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            (action == DevicePolicyManager.ACTION_PROVISIONING_SUCCESSFUL ||
                action == "android.app.action.ADMIN_POLICY_COMPLIANCE")
        ) {
            IsolatedSpace.finishProfileSetup(this)
            setResult(RESULT_OK)
        }
        finish()
    }
}
