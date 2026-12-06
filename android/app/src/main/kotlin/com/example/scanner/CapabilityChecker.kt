package com.example.scanner

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Build
import com.google.ar.core.ArCoreApk
import com.google.ar.core.Config
import com.google.ar.core.Session

/**
 * Read-only device capability probes. Nothing here starts the camera or keeps a
 * session alive; the temporary session used to query depth support is always
 * closed before returning.
 *
 * Capture modes:
 *  - depth_ar:   ARCore tracking + depth (best; metric geometry)
 *  - rgb_ar:     ARCore tracking, no depth (pose + sparse point cloud + multi-view)
 *  - rgb_camera: CameraX RGB + IMU orientation (works on any camera device)
 *  - none:       no usable camera or critically low memory
 */
internal object CapabilityChecker {
    // 3 GB phones typically report ~2700-2900 MB after kernel/GPU reservations.
    private const val DEPTH_MIN_TOTAL_MEMORY_MB = 2560
    private const val AR_RGB_MIN_TOTAL_MEMORY_MB = 900
    private const val RGB_MIN_TOTAL_MEMORY_MB = 512

    fun hasCameraPermission(context: Context): Boolean =
        context.checkSelfPermission(android.Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED

    private data class CameraHardwareInfo(
        val present: Boolean,
        val hasBack: Boolean,
        val hasFront: Boolean,
    )

    private data class DepthProbeResult(
        val sessionUsable: Boolean,
        val depthSupported: Boolean?,
        val error: String?,
    )

    fun buildReport(
        activity: Activity,
        availability: ArCoreApk.Availability,
        sessionManager: ArSessionManager,
    ): Map<String, Any?> {
        val permissionGranted = hasCameraPermission(activity)
        val cameraInfo = probeCameraHardware(activity)
        val cameraPresent = cameraInfo.present

        val activityManager = activity.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memoryInfo = ActivityManager.MemoryInfo().also(activityManager::getMemoryInfo)
        val totalMemoryMb = (memoryInfo.totalMem / (1024L * 1024L)).toInt()
        val availableMemoryMb = (memoryInfo.availMem / (1024L * 1024L)).toInt()
        val lowRamDevice = activityManager.isLowRamDevice

        val arcoreInstalled = availability == ArCoreApk.Availability.SUPPORTED_INSTALLED
        var depthSupported: Boolean? = null
        var depthProbeError: String? = null
        var arcoreSessionUsable = arcoreInstalled

        if (arcoreInstalled) {
            if (!permissionGranted) {
                depthProbeError = "Camera permission is required to query Depth API support."
            } else {
                val probe = probeDepthSupport(activity, sessionManager)
                arcoreSessionUsable = probe.sessionUsable
                depthSupported = probe.depthSupported
                depthProbeError = probe.error
            }
        } else {
            depthProbeError = "Depth support is checked once ARCore is available."
        }

        val canRunDepthAr =
            cameraPresent &&
                arcoreSessionUsable &&
                depthSupported == true &&
                !lowRamDevice &&
                totalMemoryMb >= DEPTH_MIN_TOTAL_MEMORY_MB

        val canRunRgbAr =
            cameraPresent &&
                arcoreSessionUsable &&
                !lowRamDevice &&
                totalMemoryMb >= AR_RGB_MIN_TOTAL_MEMORY_MB

        val canRunRgbCamera =
            cameraPresent &&
                totalMemoryMb >= RGB_MIN_TOTAL_MEMORY_MB

        // Always pick the highest-fidelity mode that this device's hardware and
        // memory can actually run, falling back gracefully instead of blocking.
        val captureMode = when {
            !cameraPresent -> "none"
            canRunDepthAr -> "depth_ar"
            canRunRgbAr -> "rgb_ar"
            canRunRgbCamera -> "rgb_camera"
            else -> "none"
        }

        val availableModes = buildList {
            if (canRunDepthAr) add("depth_ar")
            if (canRunRgbAr) add("rgb_ar")
            if (canRunRgbCamera) add("rgb_camera")
        }

        val requiredMemoryMb = when (captureMode) {
            "depth_ar" -> DEPTH_MIN_TOTAL_MEMORY_MB
            "rgb_ar" -> AR_RGB_MIN_TOTAL_MEMORY_MB
            else -> RGB_MIN_TOTAL_MEMORY_MB
        }
        val memorySufficient = totalMemoryMb >= requiredMemoryMb

        return mapOf(
            "arcoreStatus" to availability.name,
            "arcoreAvailable" to availability.isSupported,
            "arcoreInstalled" to arcoreInstalled,
            "arcoreSessionUsable" to arcoreSessionUsable,
            "depthSupported" to depthSupported,
            "depthProbeError" to depthProbeError,
            "captureMode" to captureMode,
            "availableModes" to availableModes,
            "cameraPermissionGranted" to permissionGranted,
            "cameraPresent" to cameraPresent,
            "hasBackCamera" to cameraInfo.hasBack,
            "hasFrontCamera" to cameraInfo.hasFront,
            "totalMemoryMb" to totalMemoryMb,
            "availableMemoryMb" to availableMemoryMb,
            "lowRamDevice" to lowRamDevice,
            "memorySufficient" to memorySufficient,
            "requiredMemoryMb" to requiredMemoryMb,
            "deviceModel" to "${Build.MANUFACTURER} ${Build.MODEL}".trim(),
            "androidSdk" to Build.VERSION.SDK_INT,
            "arcoreVersion" to arCoreVersion(activity),
        )
    }

    private fun probeCameraHardware(context: Context): CameraHardwareInfo {
        val featureAny = context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
        return try {
            val manager = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
            val ids = manager?.cameraIdList ?: emptyArray()
            var hasBack = false
            var hasFront = false
            for (id in ids) {
                val facing = manager?.getCameraCharacteristics(id)
                    ?.get(CameraCharacteristics.LENS_FACING)
                when (facing) {
                    CameraCharacteristics.LENS_FACING_BACK -> hasBack = true
                    CameraCharacteristics.LENS_FACING_FRONT -> hasFront = true
                }
            }
            CameraHardwareInfo(
                present = featureAny || ids.isNotEmpty(),
                hasBack = hasBack,
                hasFront = hasFront,
            )
        } catch (_: Exception) {
            CameraHardwareInfo(present = featureAny, hasBack = featureAny, hasFront = false)
        }
    }

    private fun probeDepthSupport(
        activity: Activity,
        sessionManager: ArSessionManager,
    ): DepthProbeResult {
        sessionManager.session?.let { existing ->
            return try {
                DepthProbeResult(
                    sessionUsable = true,
                    depthSupported = existing.isDepthModeSupported(Config.DepthMode.AUTOMATIC),
                    error = null,
                )
            } catch (e: Exception) {
                DepthProbeResult(
                    sessionUsable = false,
                    depthSupported = null,
                    error = e.message ?: e.javaClass.simpleName,
                )
            }
        }

        var temporarySession: Session? = null
        return try {
            temporarySession = Session(activity)
            DepthProbeResult(
                sessionUsable = true,
                depthSupported = temporarySession.isDepthModeSupported(Config.DepthMode.AUTOMATIC),
                error = null,
            )
        } catch (e: Exception) {
            DepthProbeResult(
                sessionUsable = false,
                depthSupported = null,
                error = e.message ?: e.javaClass.simpleName,
            )
        } finally {
            temporarySession?.close()
        }
    }

    @Suppress("DEPRECATION")
    private fun arCoreVersion(context: Context): String? = try {
        context.packageManager.getPackageInfo("com.google.ar.core", 0).versionName
    } catch (_: PackageManager.NameNotFoundException) {
        null
    }
}
