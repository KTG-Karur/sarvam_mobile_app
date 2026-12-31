package com.ktg.sarvam

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// local_auth's biometric prompt requires a FragmentActivity host.
class MainActivity : FlutterFragmentActivity() {
    private val channelName = "com.ktg.sarvam/tracking_permissions"
    private val notificationRequestCode = 8420
    private val cameraRequestCode = 8421
    private val backgroundLocationRequestCode = 8422
    private var pendingResult: MethodChannel.Result? = null
    private var pendingCameraResult: MethodChannel.Result? = null
    private var pendingBackgroundResult: MethodChannel.Result? = null
    /** Set when this screen goes to the background: proof that a settings screen or dialog really opened. */
    private var pausedSinceLaunch = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestBatteryOptimizationExemption" -> {
                        requestBatteryOptimizationExemption()
                        result.success(true)
                    }
                    "requestNotificationPermission" -> requestNotificationPermission(result)
                    "requestCameraPermission" -> requestCameraPermission(result)
                    "isIgnoringBatteryOptimizations" -> result.success(isIgnoringBatteryOptimizations())
                    "openBatterySettings" -> result.success(openBatterySettings())
                    "requestBackgroundLocation" -> requestBackgroundLocation(result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.ktg.sarvam/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Unique to this phone (and this app's signing key). Build.ID is not: phones share it.
                    "androidId" -> result.success(
                        Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID),
                    )
                    else -> result.notImplemented()
                }
            }
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        return getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)
    }

    private fun requestCameraPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
        } else {
            pendingCameraResult = result
            requestPermissions(arrayOf(Manifest.permission.CAMERA), cameraRequestCode)
        }
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                    checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
                ) {
            result.success(true)
        } else {
            pendingResult = result
            requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                notificationRequestCode,
            )
        }
    }

    private fun requestBatteryOptimizationExemption() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val powerManager = getSystemService(PowerManager::class.java)
        if (powerManager.isIgnoringBatteryOptimizations(packageName)) return
        try {
            startActivity(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                    data = Uri.parse("package:$packageName")
                },
            )
        } catch (_: Exception) {
            // Device/OEM settings can reject this intent; the foreground
            // service still starts and users can allow it from Settings.
        }
    }

    /**
     * Asks for background location on its own. On Android 11+ this opens this app's location permission page
     * ("Allow all the time"); asked together with the foreground permissions, Android refuses it without showing
     * anything. When Android shows nothing (it will not ask again), this app's info page is opened instead
     * (Permissions > Location). Answers true when it was granted.
     */
    private fun requestBackgroundLocation(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            startActivity(appInfoIntent())
            result.success(false)
            return
        }
        if (checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingBackgroundResult?.success(false)
        pendingBackgroundResult = result
        pausedSinceLaunch = false
        requestPermissions(arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION), backgroundLocationRequestCode)
    }

    override fun onPause() {
        super.onPause()
        pausedSinceLaunch = true
    }

    private fun appInfoIntent() = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
        data = Uri.parse("package:$packageName")
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }

    /**
     * Opens the first of [intents] that really shows something. Some phones accept a settings intent and then show
     * nothing; if this screen is not covered within a moment, the next one is tried. App info is the last resort.
     */
    private fun openFirstThatShows(intents: List<Intent>) {
        val remaining = intents.toMutableList()
        while (remaining.isNotEmpty()) {
            val intent = remaining.removeAt(0)
            pausedSinceLaunch = false
            try {
                startActivity(intent)
            } catch (_: Exception) {
                continue
            }
            if (remaining.isNotEmpty()) {
                Handler(Looper.getMainLooper()).postDelayed({
                    if (!pausedSinceLaunch && !isFinishing) openFirstThatShows(remaining)
                }, 1500)
            }
            return
        }
    }

    /**
     * Battery optimisation: the "Allow" dialog for this app, else the phone's battery optimisation list, else this
     * app's info page.
     */
    private fun openBatterySettings(): Boolean {
        val intents = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            intents += Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                data = Uri.parse("package:$packageName")
            }
            intents += Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
        }
        intents += appInfoIntent()
        openFirstThatShows(intents)
        return true
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == notificationRequestCode) {
            pendingResult?.success(
                grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED,
            )
            pendingResult = null
        } else if (requestCode == cameraRequestCode) {
            pendingCameraResult?.success(
                grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED,
            )
            pendingCameraResult = null
        } else if (requestCode == backgroundLocationRequestCode) {
            val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
            // Refused without anything on screen: Android will not show the page again, so open app info.
            if (!granted && !pausedSinceLaunch) {
                try {
                    startActivity(appInfoIntent())
                } catch (_: Exception) {
                }
            }
            pendingBackgroundResult?.success(granted)
            pendingBackgroundResult = null
        }
    }
}
