package com.example.scanner

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.graphics.ImageFormat
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.CameraCharacteristics
import android.os.SystemClock
import android.util.Log
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.core.CameraInfo
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import org.json.JSONObject
import java.io.BufferedWriter
import java.io.File
import java.io.FileWriter
import java.io.IOException
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * RGB-only fallback capture for devices without ARCore (or without the Depth
 * API). CameraX delivers frames; device orientation comes from the rotation
 * vector sensor. There is no metric camera pose here, so later reconstruction
 * uses photogrammetry/parallax estimation rather than metric depth fusion.
 * Nothing is fabricated: frames are tagged captureMode=rgb_camera and poseSource=imu.
 */
class RgbCaptureManager(
    private val activity: Activity,
    private val emit: (Map<String, Any?>) -> Unit,
) {
    companion object {
        private const val TAG = "RgbCaptureManager"
        private const val MAX_PENDING_FRAMES = 3
        private const val JPEG_QUALITY = 92
        private const val TARGET_WIDTH = 1280
        private const val TARGET_HEIGHT = 720
        private const val LOW_RAM_WIDTH = 960
        private const val LOW_RAM_HEIGHT = 540
    }

    private data class Intrinsics(
        val fx: Double,
        val fy: Double,
        val cx: Double,
        val cy: Double,
        val width: Int,
        val height: Int,
        val approximate: Boolean,
    )

    private data class FrameRecord(
        val index: Int,
        val timestampNs: Long,
        val capturedAtMs: Long,
        val width: Int,
        val height: Int,
        val rotationDegrees: Int,
        val y: YuvPlane,
        val u: YuvPlane,
        val v: YuvPlane,
        val intrinsics: Intrinsics,
        val orientation: FloatArray?,
        val orientationTimestampNs: Long,
    )

    private val lock = Any()
    private val pending = AtomicInteger(0)

    @Volatile
    private var active = false

    @Volatile
    private var finishing = false

    @Volatile
    private var frameCount = 0

    @Volatile
    private var droppedFrames = 0

    @Volatile
    private var bytesWritten = 0L

    @Volatile
    private var lastMeanLuma = 0.0

    private var projectDir: File? = null
    private var projectId: String = ""
    private var projectName: String = ""
    private var captureIntervalMs = 500L
    private var startWallMs = 0L
    private var finishedWallMs: Long? = null
    private var lastCapturedWallMs = 0L
    private var nextIndex = 1
    private var writer: BufferedWriter? = null
    private var executor: ExecutorService? = null

    private var previewView: PreviewView? = null
    private var cameraProvider: ProcessCameraProvider? = null
    private var bound = false
    private var activityResumed = false
    private val analysisExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "rgb-frame-analyzer").apply { isDaemon = true }
    }

    private var focalMm: Float? = null
    private var sensorWidthMm: Float? = null
    private var sensorHeightMm: Float? = null

    private val sensorManager =
        activity.getSystemService(Activity.SENSOR_SERVICE) as SensorManager
    private var rotationSensor: Sensor? = null

    @Volatile
    private var latestOrientation: FloatArray? = null

    @Volatile
    private var latestOrientationNs = 0L

    private val sensorListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent) {
            if (
                event.sensor.type == Sensor.TYPE_ROTATION_VECTOR ||
                event.sensor.type == Sensor.TYPE_GAME_ROTATION_VECTOR ||
                event.sensor.type == Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR
            ) {
                // getQuaternionFromVector returns [w, x, y, z] regardless of
                // whether the hardware vector exposes 3, 4, or 5 elements.
                val wxyz = FloatArray(4)
                SensorManager.getQuaternionFromVector(wxyz, event.values)
                latestOrientation = floatArrayOf(wxyz[1], wxyz[2], wxyz[3], wxyz[0])
                latestOrientationNs = event.timestamp
            }
        }

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
    }

    fun initialize() {
        registerOrientationSensor()
        if (cameraProvider != null) {
            maybeBind()
            emit(
                mapOf(
                    "type" to "session",
                    "state" to "initialized",
                    "captureMode" to "rgb_camera",
                    "depthSupported" to false,
                ),
            )
            return
        }
        val future = ProcessCameraProvider.getInstance(activity)
        future.addListener({
            try {
                cameraProvider = future.get()
                maybeBind()
                emit(
                    mapOf(
                        "type" to "session",
                        "state" to "initialized",
                        "captureMode" to "rgb_camera",
                        "depthSupported" to false,
                    ),
                )
            } catch (e: Exception) {
                Log.e(TAG, "CameraX initialization failed", e)
                emitError("camera_initialize_failed", e)
            }
        }, ContextCompat.getMainExecutor(activity))
    }

    private fun registerOrientationSensor() {
        if (rotationSensor != null) return
        val sensor = sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            ?: sensorManager.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
            ?: sensorManager.getDefaultSensor(Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR)
        rotationSensor = sensor
        sensor?.let {
            sensorManager.registerListener(sensorListener, it, SensorManager.SENSOR_DELAY_GAME)
        }
    }

    fun attachView(view: PreviewView) {
        previewView = view
        maybeBind()
    }

    fun detachView(view: PreviewView) {
        if (previewView !== view) return
        previewView = null
        unbind()
    }

    fun onResume() {
        activityResumed = true
        maybeBind()
    }

    fun onPause() {
        activityResumed = false
        unbind()
    }

    fun disposeSession() {
        stopAsync()
        unbind()
        rotationSensor?.let { sensorManager.unregisterListener(sensorListener, it) }
        rotationSensor = null
    }

    fun shutdown() {
        disposeSession()
        analysisExecutor.shutdown()
    }

    private fun isActivityResumed(): Boolean {
        val owner = activity as? LifecycleOwner ?: return activityResumed
        return activityResumed || owner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
    }

    private fun chooseCameraSelector(provider: ProcessCameraProvider): CameraSelector {
        if (provider.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA)) {
            return CameraSelector.DEFAULT_BACK_CAMERA
        }
        if (provider.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA)) {
            return CameraSelector.DEFAULT_FRONT_CAMERA
        }
        return CameraSelector.Builder().build()
    }

    private fun maybeBind() {
        val provider = cameraProvider ?: return
        val view = previewView ?: return
        if (!isActivityResumed() || bound) return

        val activityManager = activity.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val targetSize = if (activityManager.isLowRamDevice) {
            android.util.Size(LOW_RAM_WIDTH, LOW_RAM_HEIGHT)
        } else {
            android.util.Size(TARGET_WIDTH, TARGET_HEIGHT)
        }

        val preview = Preview.Builder().build().apply {
            setSurfaceProvider(view.surfaceProvider)
        }
        val analysis = ImageAnalysis.Builder()
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_YUV_420_888)
            .setResolutionSelector(
                ResolutionSelector.Builder()
                    .setResolutionStrategy(
                        ResolutionStrategy(
                            targetSize,
                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                        ),
                    )
                    .build(),
            )
            .build()
            .apply { setAnalyzer(analysisExecutor, ::analyze) }

        try {
            val selector = chooseCameraSelector(provider)
            val camera = provider.bindToLifecycle(
                activity as LifecycleOwner,
                selector,
                preview,
                analysis,
            )
            updateCharacteristics(camera.cameraInfo)
            bound = true
            emit(
                mapOf(
                    "type" to "tracking",
                    "state" to "TRACKING",
                    "reason" to "NONE",
                    "depthAvailable" to false,
                    "timestampMs" to System.currentTimeMillis(),
                ),
            )
            emit(
                mapOf(
                    "type" to "session",
                    "state" to "resumed",
                    "captureMode" to "rgb_camera",
                ),
            )
        } catch (e: Exception) {
            Log.e(TAG, "CameraX bind failed", e)
            emitError("camera_bind_failed", e)
        }
    }

    private fun unbind() {
        if (!bound) return
        bound = false
        try {
            cameraProvider?.unbindAll()
        } catch (e: Exception) {
            Log.w(TAG, "CameraX unbind failed", e)
        }
        emit(
            mapOf(
                "type" to "tracking",
                "state" to "PAUSED",
                "reason" to "CAMERA_UNAVAILABLE",
                "depthAvailable" to false,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
        emit(mapOf("type" to "session", "state" to "paused"))
    }

    private fun updateCharacteristics(cameraInfo: CameraInfo) {
        try {
            val info = Camera2CameraInfo.from(cameraInfo)
            focalMm = info.getCameraCharacteristic(
                CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS,
            )?.firstOrNull()
            info.getCameraCharacteristic(
                CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE,
            )?.let { size ->
                sensorWidthMm = size.width
                sensorHeightMm = size.height
            }
        } catch (e: Exception) {
            Log.w(TAG, "Could not read camera intrinsics; using image centre only", e)
        }
    }

    @Synchronized
    fun start(
        directory: String,
        projectId: String,
        projectName: String,
        intervalMs: Long,
    ) {
        if (active) throw IllegalStateException("A scan is already capturing frames.")

        val dir = File(directory)
        if (!dir.isDirectory && !dir.mkdirs()) {
            throw IOException("Could not create project directory: $directory")
        }
        File(dir, "images").mkdirs()

        val indexFile = File(dir, "frames.jsonl")
        if (indexFile.exists() && !indexFile.delete()) {
            throw IOException("Could not reset ${indexFile.absolutePath}")
        }

        this.projectDir = dir
        this.projectId = projectId
        this.projectName = projectName
        this.captureIntervalMs = intervalMs
        this.startWallMs = System.currentTimeMillis()
        this.finishedWallMs = null
        this.lastCapturedWallMs = 0L
        this.nextIndex = 1
        this.frameCount = 0
        this.droppedFrames = 0
        this.bytesWritten = 0L
        this.lastMeanLuma = 0.0
        this.finishing = false
        this.active = true
        this.writer = BufferedWriter(FileWriter(indexFile, true))
        this.executor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "rgb-frame-writer").apply { isDaemon = true }
        }

        writeMetadata("capturing")
        emit(progressMap())
    }

    @Synchronized
    fun pause() {
        if (projectDir == null || finishing) return
        active = false
        emit(progressMap())
    }

    @Synchronized
    fun resume() {
        if (projectDir == null || finishing) return
        active = true
        lastCapturedWallMs = 0L
        emit(progressMap())
    }

    private fun analyze(proxy: ImageProxy) {
        try {
            if (!active || finishing) return
            val now = SystemClock.elapsedRealtime()
            if (now - lastCapturedWallMs < captureIntervalMs) return
            if (pending.get() >= MAX_PENDING_FRAMES) {
                droppedFrames++
                emit(progressMap())
                return
            }
            if (proxy.format != ImageFormat.YUV_420_888) {
                throw IOException("Unexpected camera image format: ${proxy.format}")
            }

            val planes = proxy.planes
            if (planes.size < 3) {
                throw IOException("Camera image did not expose three YUV planes.")
            }
            val record = FrameRecord(
                index = synchronized(this) { nextIndex++ },
                timestampNs = proxy.imageInfo.timestamp,
                capturedAtMs = System.currentTimeMillis(),
                width = proxy.width,
                height = proxy.height,
                rotationDegrees = proxy.imageInfo.rotationDegrees,
                y = copyPlane(planes[0]),
                u = copyPlane(planes[1]),
                v = copyPlane(planes[2]),
                intrinsics = intrinsicsFor(proxy.width, proxy.height),
                orientation = latestOrientation?.copyOf(),
                orientationTimestampNs = latestOrientationNs,
            )

            lastCapturedWallMs = now
            val writerExecutor = executor ?: return
            pending.incrementAndGet()
            try {
                writerExecutor.execute {
                    try {
                        writeRecord(record)
                    } catch (t: Throwable) {
                        emitError("frame_write_failed", t)
                    } finally {
                        pending.decrementAndGet()
                    }
                }
            } catch (_: RejectedExecutionException) {
                pending.decrementAndGet()
                droppedFrames++
            }
        } catch (e: Exception) {
            emitError("frame_capture_failed", e)
        } finally {
            proxy.close()
        }
    }

    private fun copyPlane(plane: ImageProxy.PlaneProxy): YuvPlane {
        val buffer = plane.buffer.duplicate()
        buffer.rewind()
        val bytes = ByteArray(buffer.remaining())
        buffer.get(bytes)
        return YuvPlane(bytes, plane.rowStride, plane.pixelStride)
    }

    private fun intrinsicsFor(width: Int, height: Int): Intrinsics {
        val focal = focalMm
        val sensorWidth = sensorWidthMm
        val sensorHeight = sensorHeightMm
        if (focal == null || sensorWidth == null || sensorHeight == null ||
            focal <= 0f || sensorWidth <= 0f || sensorHeight <= 0f
        ) {
            // Fall back to an approximate ~60 deg horizontal FOV so 3D
            // unprojection never divides by zero on virtual/emulated cameras.
            val approxFocal = width * 0.8660254
            return Intrinsics(
                fx = approxFocal,
                fy = approxFocal,
                cx = width / 2.0,
                cy = height / 2.0,
                width = width,
                height = height,
                approximate = true,
            )
        }

        val sensorAspect = sensorWidth.toDouble() / sensorHeight.toDouble()
        val imageAspect = width.toDouble() / height
        val usedSensorWidth = if (imageAspect >= sensorAspect) {
            sensorWidth.toDouble()
        } else {
            sensorHeight.toDouble() * imageAspect
        }
        val fx = focal.toDouble() * width / usedSensorWidth
        return Intrinsics(
            fx = fx,
            fy = fx,
            cx = width / 2.0,
            cy = height / 2.0,
            width = width,
            height = height,
            approximate = true,
        )
    }

    private fun writeRecord(record: FrameRecord) {
        val dir = projectDir ?: return
        val baseName = String.format(Locale.US, "frame_%06d", record.index)
        val nv21 = YuvJpeg.toNv21(
            record.width,
            record.height,
            record.y,
            record.u,
            record.v,
        )
        val meanLuma = YuvJpeg.meanLuma(record.width, record.height, record.y)

        val imageFile = File(File(dir, "images"), "$baseName.jpg")
        YuvJpeg.writeJpeg(nv21, record.width, record.height, JPEG_QUALITY, imageFile)

        val line = buildFrameJson(record, imageFile.name, meanLuma)
        val addedBytes = imageFile.length()

        synchronized(lock) {
            val currentWriter = writer ?: return
            currentWriter.write(line)
            currentWriter.newLine()
            currentWriter.flush()
            frameCount++
            bytesWritten += addedBytes
            lastMeanLuma = meanLuma
        }
        emit(progressMap())
    }

    private fun buildFrameJson(
        record: FrameRecord,
        imageName: String,
        meanLuma: Double,
    ): String {
        val json = JSONObject().apply {
            put("index", record.index)
            put("timestampNs", record.timestampNs)
            put("capturedAtMs", record.capturedAtMs)
            put("captureMode", "rgb_camera")
            put("image", "images/$imageName")
            put("imageWidth", record.width)
            put("imageHeight", record.height)
            put("imageFormat", "YUV_420_888")
            put("rotationDegrees", record.rotationDegrees)
            put("poseSource", "imu")
            record.orientation?.let { orientation ->
                put("orientation", JSONObject().apply {
                    put("x", orientation.getOrElse(0) { 0f }.toDouble())
                    put("y", orientation.getOrElse(1) { 0f }.toDouble())
                    put("z", orientation.getOrElse(2) { 0f }.toDouble())
                    put("w", orientation.getOrElse(3) { 1f }.toDouble())
                    put("timestampNs", record.orientationTimestampNs)
                    put("sensor", "TYPE_ROTATION_VECTOR")
                })
            }
            put("intrinsics", JSONObject().apply {
                put("fx", record.intrinsics.fx)
                put("fy", record.intrinsics.fy)
                put("cx", record.intrinsics.cx)
                put("cy", record.intrinsics.cy)
                put("width", record.intrinsics.width)
                put("height", record.intrinsics.height)
                put("approximate", record.intrinsics.approximate)
            })
            put("depthAvailable", false)
            put("quality", JSONObject().apply {
                put("meanLuma", meanLuma)
            })
        }
        return json.toString()
    }

    fun finish(): Map<String, Any?> = drainAndClose(requestedStatus = "captured")

    fun stopAndDrain(): Map<String, Any?> = drainAndClose(requestedStatus = "stopped")

    @Synchronized
    fun stopAsync() {
        if (projectDir == null) return
        active = false
        finishing = true
        val currentExecutor = executor
        executor = null
        try {
            currentExecutor?.execute {
                synchronized(lock) {
                    try {
                        writer?.flush()
                        writer?.close()
                    } catch (e: IOException) {
                        Log.w(TAG, "Failed to close frame index", e)
                    }
                    writer = null
                }
            }
        } catch (_: RejectedExecutionException) {
            // Writer was already shutting down.
        }
        currentExecutor?.shutdown()
    }

    fun progressMap(): Map<String, Any?> {
        val elapsed = when {
            startWallMs == 0L -> 0L
            else -> (finishedWallMs ?: System.currentTimeMillis()) - startWallMs
        }
        return mapOf(
            "type" to "capture",
            "isActive" to active,
            "frameCount" to frameCount,
            "droppedFrames" to droppedFrames,
            "depthUnavailableFrames" to 0,
            "bytesWritten" to bytesWritten,
            "elapsedMs" to elapsed,
            "meanLuma" to lastMeanLuma,
            "depthValidRatio" to 0.0,
            "captureIntervalMs" to captureIntervalMs,
        )
    }

    private fun drainAndClose(requestedStatus: String): Map<String, Any?> {
        val currentExecutor: ExecutorService?
        synchronized(this) {
            if (projectDir == null) return emptySummary(requestedStatus)
            if (finishing) return summaryMap(requestedStatus)
            finishing = true
            active = false
            currentExecutor = executor
            executor = null
        }

        currentExecutor?.shutdown()
        try {
            if (currentExecutor?.awaitTermination(20, TimeUnit.SECONDS) != true) {
                currentExecutor?.shutdownNow()
            }
        } catch (_: InterruptedException) {
            currentExecutor?.shutdownNow()
            Thread.currentThread().interrupt()
        }

        synchronized(lock) {
            try {
                writer?.flush()
                writer?.close()
            } catch (e: IOException) {
                Log.w(TAG, "Failed to close frame index", e)
            }
            writer = null
        }

        val finalStatus = if (requestedStatus == "captured" && frameCount == 0) {
            "empty"
        } else {
            requestedStatus
        }
        finishedWallMs = System.currentTimeMillis()
        writeMetadata(finalStatus)
        emit(
            mapOf(
                "type" to "session",
                "state" to "finished",
                "status" to finalStatus,
                "frameCount" to frameCount,
            ),
        )
        return summaryMap(finalStatus)
    }

    private fun summaryMap(status: String): Map<String, Any?> = mapOf(
        "status" to status,
        "frameCount" to frameCount,
        "droppedFrames" to droppedFrames,
        "depthUnavailableFrames" to 0,
        "durationMs" to if (startWallMs == 0L) 0L else {
            (finishedWallMs ?: System.currentTimeMillis()) - startWallMs
        },
        "bytesWritten" to bytesWritten,
    )

    private fun emptySummary(status: String): Map<String, Any?> = mapOf(
        "status" to status,
        "frameCount" to 0,
        "droppedFrames" to 0,
        "depthUnavailableFrames" to 0,
        "durationMs" to 0L,
        "bytesWritten" to 0L,
    )

    private fun writeMetadata(status: String) {
        val dir = projectDir ?: return
        val json = JSONObject().apply {
            put("schemaVersion", 1)
            put("projectId", projectId)
            put("name", projectName)
            put("status", status)
            put("captureMode", "rgb_camera")
            put("startedAtMs", startWallMs)
            put("finishedAtMs", finishedWallMs ?: JSONObject.NULL)
            put("captureIntervalMs", captureIntervalMs)
            put("frameCount", frameCount)
            put("droppedFrames", droppedFrames)
            put("depthAvailable", false)
            put("device", JSONObject().apply {
                put("manufacturer", android.os.Build.MANUFACTURER)
                put("model", android.os.Build.MODEL)
                put("device", android.os.Build.DEVICE)
                put("androidSdk", android.os.Build.VERSION.SDK_INT)
            })
            put(
                "coordinateSystem",
                "No metric camera pose. Orientation is the Android rotation vector; " +
                    "intrinsics are approximate and refer to the unrotated sensor image.",
            )
            put("storage", JSONObject().apply {
                put("images", "images/")
                put("index", "frames.jsonl")
            })
        }
        YuvJpeg.writeJson(File(dir, "metadata.json"), json)
    }

    private fun emitError(code: String, throwable: Throwable) {
        Log.e(TAG, "$code: ${throwable.message}", throwable)
        emit(
            mapOf(
                "type" to "error",
                "code" to code,
                "message" to (throwable.message ?: throwable.javaClass.simpleName),
            ),
        )
    }
}
