package com.example.scanner

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.ar.core.ArCoreApk
import com.google.ar.core.exceptions.UnavailableUserDeclinedInstallationException
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import java.io.File

/**
 * Flutter-facing capture API.
 *
 * Ownership:
 *  - This plugin owns [ArSessionManager] for the lifetime of the engine.
 *  - The ARCore Session is created in initialize() and released in
 *    disposeSession()/onDetachedFromEngine()/onDestroy().
 *  - All MethodChannel calls arrive on the Android main thread. Frame capture
 *    and file writes happen on the GL thread and a single writer thread
 *    respectively; nothing large crosses the platform channel.
 */
class ScannerPlugin(private val activity: Activity) :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        private const val TAG = "ScannerPlugin"
        private const val METHOD_CHANNEL = "com.example.scanner/scanner"
        private const val EVENT_CHANNEL = "com.example.scanner/events"
        private const val VIEW_TYPE = "com.example.scanner/ar_preview"
        private const val CAMERA_VIEW_TYPE = "com.example.scanner/camera_preview"
        private const val CAMERA_PERMISSION_REQUEST = 4101
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private var eventSink: EventChannel.EventSink? = null
    private var pendingPermissionResult: MethodChannel.Result? = null

    private val sessionManager = ArSessionManager(activity, ::emit)
    private val rgbManager = RgbCaptureManager(activity, ::emit)

    /** Capture engine selected by the Flutter setup screen. */
    private var captureMode = "depth_ar"

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)
        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)
        binding.platformViewRegistry.registerViewFactory(
            VIEW_TYPE,
            ArCoreViewFactory(sessionManager),
        )
        binding.platformViewRegistry.registerViewFactory(
            CAMERA_VIEW_TYPE,
            CameraPreviewViewFactory(rgbManager),
        )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
        sessionManager.disposeSession()
        rgbManager.shutdown()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun emit(event: Map<String, Any?>) {
        mainHandler.post { eventSink?.success(event) }
    }

    fun onResume() {
        sessionManager.onResume()
        rgbManager.onResume()
    }

    fun onPause() {
        sessionManager.onPause()
        rgbManager.onPause()
    }

    fun onDestroy() {
        sessionManager.disposeSession()
        rgbManager.disposeSession()
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (requestCode != CAMERA_PERMISSION_REQUEST) return
        val granted =
            grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        pendingPermissionResult?.success(granted)
        pendingPermissionResult = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "checkCapabilities" -> checkCapabilities(result)
            "requestCameraPermission" -> requestCameraPermission(result)
            "requestArCoreInstall" -> requestArCoreInstall(result)
            "initialize" -> initialize(call, result)
            "startScan" -> startScan(call, result)
            "pauseScan" -> {
                if (isRgbMode) rgbManager.pause() else sessionManager.captureManager.pause()
                result.success(captureProgress())
            }
            "resumeScan" -> {
                if (isRgbMode) rgbManager.resume() else sessionManager.captureManager.resume()
                result.success(captureProgress())
            }
            "finishScan" -> finishScan(result)
            "stopScan" -> stopScan(result)
            "getScanProgress" -> result.success(captureProgress())
            "disposeSession" -> {
                sessionManager.disposeSession()
                rgbManager.disposeSession()
                result.success(null)
            }
            "reconstruct", "cancelReconstruction", "exportModel" ->
                result.error(
                    "not_implemented",
                    "${call.method} belongs to a later milestone and is not available yet.",
                    null,
                )
            else -> result.notImplemented()
        }
    }

    private fun checkCapabilities(result: MethodChannel.Result) {
        val apk = ArCoreApk.getInstance()
        val immediate = apk.checkAvailability(activity)
        if (immediate.isTransient) {
            apk.checkAvailabilityAsync(activity) { resolved ->
                mainHandler.post {
                    result.success(
                        CapabilityChecker.buildReport(activity, resolved, sessionManager),
                    )
                }
            }
        } else {
            result.success(CapabilityChecker.buildReport(activity, immediate, sessionManager))
        }
    }

    private fun requestCameraPermission(result: MethodChannel.Result) {
        if (CapabilityChecker.hasCameraPermission(activity)) {
            result.success(true)
            return
        }
        if (pendingPermissionResult != null) {
            result.error("permission_request_in_progress", "A camera permission request is already open.", null)
            return
        }
        pendingPermissionResult = result
        activity.requestPermissions(
            arrayOf(Manifest.permission.CAMERA),
            CAMERA_PERMISSION_REQUEST,
        )
    }

    private fun requestArCoreInstall(result: MethodChannel.Result) {
        try {
            val status = ArCoreApk.getInstance().requestInstall(activity, true)
            result.success(mapOf("status" to status.name))
        } catch (e: UnavailableUserDeclinedInstallationException) {
            result.success(mapOf("status" to "DECLINED"))
        } catch (e: Exception) {
            Log.e(TAG, "ARCore install request failed", e)
            result.error("arcore_install_failed", e.message, null)
        }
    }

    private fun initialize(call: MethodCall, result: MethodChannel.Result) {
        val mode = call.argument<String>("captureMode") ?: "depth_ar"
        if (mode != "depth_ar" && mode != "rgb_ar" && mode != "rgb_camera") {
            result.error("unsupported_capture_mode", "Unknown capture mode: $mode", null)
            return
        }
        captureMode = mode

        if (mode == "rgb_camera") {
            try {
                rgbManager.initialize()
                result.success(
                    mapOf(
                        "captureMode" to mode,
                        "sessionInitialized" to true,
                    ),
                )
            } catch (e: Exception) {
                Log.e(TAG, "RGB camera initialization failed", e)
                result.error("camera_initialize_failed", e.message, null)
            }
            return
        }

        try {
            result.success(
                sessionManager.initialize(enableDepth = mode == "depth_ar") +
                    mapOf("captureMode" to mode),
            )
        } catch (e: SecurityException) {
            result.error("camera_permission_denied", e.message, null)
        } catch (e: Exception) {
            Log.e(TAG, "ARCore session initialization failed", e)
            result.error("arcore_initialize_failed", e.message, null)
        }
    }

    private fun startScan(call: MethodCall, result: MethodChannel.Result) {
        val directory = call.argument<String>("projectDirectory")
        val projectId = call.argument<String>("projectId")
        val projectName = call.argument<String>("projectName")
        val intervalMs = (call.argument<Number>("captureIntervalMs")?.toLong() ?: 500L)
            .coerceIn(200L, 5_000L)

        if (directory.isNullOrBlank() || projectId.isNullOrBlank()) {
            result.error("invalid_arguments", "projectDirectory and projectId are required.", null)
            return
        }
        if (!isWithinAppStorage(directory)) {
            result.error(
                "invalid_project_directory",
                "Project directory must be inside the app's private storage.",
                null,
            )
            return
        }
        if (!CapabilityChecker.hasCameraPermission(activity)) {
            result.error("camera_permission_denied", "Camera permission has not been granted.", null)
            return
        }
        if (isRgbMode) {
            try {
                rgbManager.start(
                    directory = directory,
                    projectId = projectId,
                    projectName = projectName ?: projectId,
                    intervalMs = intervalMs,
                )
                result.success(rgbManager.progressMap())
            } catch (e: IllegalStateException) {
                result.error("scan_already_active", e.message, null)
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start RGB scan", e)
                result.error("start_scan_failed", e.message, null)
            }
            return
        }

        if (sessionManager.session == null) {
            result.error("session_not_initialized", "Call initialize() before startScan().", null)
            return
        }

        try {
            sessionManager.captureManager.start(
                directory = directory,
                projectId = projectId,
                projectName = projectName ?: projectId,
                intervalMs = intervalMs,
                mode = captureMode,
            )
            result.success(sessionManager.captureManager.progressMap())
        } catch (e: IllegalStateException) {
            result.error("scan_already_active", e.message, null)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start scan", e)
            result.error("start_scan_failed", e.message, null)
        }
    }

    private fun finishScan(result: MethodChannel.Result) {
        Thread({
            try {
                val summary = if (isRgbMode) {
                    rgbManager.finish()
                } else {
                    sessionManager.captureManager.finish()
                }
                mainHandler.post { result.success(summary) }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to finish scan", e)
                mainHandler.post { result.error("finish_scan_failed", e.message, null) }
            }
        }, "scan-finish").start()
    }

    private fun stopScan(result: MethodChannel.Result) {
        Thread({
            try {
                val summary = if (isRgbMode) {
                    rgbManager.stopAndDrain()
                } else {
                    sessionManager.captureManager.stopAndDrain()
                }
                mainHandler.post { result.success(summary) }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to stop scan", e)
                mainHandler.post { result.error("stop_scan_failed", e.message, null) }
            }
        }, "scan-stop").start()
    }

    private val isRgbMode: Boolean
        get() = captureMode == "rgb_camera"

    private fun captureProgress(): Map<String, Any?> =
        if (isRgbMode) {
            rgbManager.progressMap()
        } else {
            sessionManager.captureManager.progressMap()
        }

    private fun isWithinAppStorage(path: String): Boolean {
        val target = try {
            File(path).canonicalFile
        } catch (_: Exception) {
            return false
        }
        val roots = listOfNotNull(
            activity.filesDir,
            activity.cacheDir,
            activity.getExternalFilesDir(null),
            // path_provider's application documents directory lives directly
            // under the app data dir, not under filesDir.
            File(activity.applicationInfo.dataDir),
        )
        return roots.any { root ->
            val rootPath = root.canonicalPath
            target.path == rootPath || target.path.startsWith("$rootPath${File.separator}")
        }
    }
}
