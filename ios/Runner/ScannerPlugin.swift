import AVFoundation
import CoreMotion
import Flutter
import UIKit

/// Native iOS RGB + IMU capture engine matching the Android ScannerPlugin
/// MethodChannel / EventChannel / PlatformView contract.
final class ScannerPlugin: NSObject, FlutterPlugin, FlutterStreamHandler,
  AVCaptureVideoDataOutputSampleBufferDelegate
{
  private static let methodChannelName = "com.example.scanner/scanner"
  private static let eventChannelName = "com.example.scanner/events"
  private static let cameraViewType = "com.example.scanner/camera_preview"

  private var eventSink: FlutterEventSink?
  private let sessionQueue = DispatchQueue(label: "com.example.scanner.ios.session")
  private let writerQueue = DispatchQueue(label: "com.example.scanner.ios.writer")
  private let motionManager = CMMotionManager()

  private var captureSession: AVCaptureSession?
  private var previewLayer: AVCaptureVideoPreviewLayer?
  private weak var previewContainer: CameraPreviewContainerView?

  private var active = false
  private var finishing = false
  private var projectDir: URL?
  private var projectId = ""
  private var projectName = ""
  private var captureIntervalMs: Int = 500
  private var startWallMs: Int64 = 0
  private var finishedWallMs: Int64?
  private var lastCapturedUptime: TimeInterval = 0
  private var nextIndex = 1
  private var frameCount = 0
  private var droppedFrames = 0
  private var bytesWritten: Int64 = 0
  private var lastMeanLuma: Double = 0
  private var pendingWrites = 0
  private let maxPendingWrites = 3
  private var indexHandle: FileHandle?

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = ScannerPlugin()
    let methodChannel = FlutterMethodChannel(
      name: methodChannelName,
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(instance, channel: methodChannel)

    let eventChannel = FlutterEventChannel(
      name: eventChannelName,
      binaryMessenger: registrar.messenger()
    )
    eventChannel.setStreamHandler(instance)

    registrar.register(
      IosCameraPreviewFactory(plugin: instance),
      withId: cameraViewType
    )
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  private func emit(_ event: [String: Any?]) {
    DispatchQueue.main.async { [weak self] in
      self?.eventSink?(event)
    }
  }

  func attachPreview(_ container: CameraPreviewContainerView) {
    previewContainer = container
    if let session = captureSession {
      container.bind(session: session)
    }
  }

  func detachPreview(_ container: CameraPreviewContainerView) {
    if previewContainer === container {
      previewContainer = nil
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "checkCapabilities":
      result(buildCapabilitiesReport())
    case "requestCameraPermission":
      requestCameraPermission(result: result)
    case "requestArCoreInstall":
      result(["status": "UNSUPPORTED"])
    case "initialize":
      initializeCapture(call: call, result: result)
    case "startScan":
      startScan(call: call, result: result)
    case "pauseScan":
      sessionQueue.async { [weak self] in
        guard let self else { return }
        self.active = false
        let progress = self.progressMap()
        self.emit(progress)
        DispatchQueue.main.async { result(progress) }
      }
    case "resumeScan":
      sessionQueue.async { [weak self] in
        guard let self else { return }
        self.active = true
        self.lastCapturedUptime = 0
        let progress = self.progressMap()
        self.emit(progress)
        DispatchQueue.main.async { result(progress) }
      }
    case "finishScan":
      finishOrStop(requestedStatus: "captured", result: result)
    case "stopScan":
      finishOrStop(requestedStatus: "stopped", result: result)
    case "getScanProgress":
      result(progressMap())
    case "disposeSession":
      disposeSession()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func availableCameras() -> [AVCaptureDevice] {
    let discovery = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
      mediaType: .video,
      position: .unspecified
    )
    return discovery.devices
  }

  private func buildCapabilitiesReport() -> [String: Any?] {
    let devices = availableCameras()
    let hasBack = devices.contains { $0.position == .back }
    let hasFront = devices.contains { $0.position == .front }
    let cameraPresent = !devices.isEmpty
    let authStatus = AVCaptureDevice.authorizationStatus(for: .video)
    let permissionGranted = authStatus == .authorized
    let totalMemoryMb = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
    let captureMode = cameraPresent ? "rgb_camera" : "none"

    return [
      "arcoreStatus": "UNSUPPORTED_DEVICE_NOT_CAPABLE",
      "arcoreAvailable": false,
      "arcoreInstalled": false,
      "arcoreSessionUsable": false,
      "depthSupported": false,
      "depthProbeError": "iOS captures RGB + CoreMotion orientation.",
      "captureMode": captureMode,
      "availableModes": cameraPresent ? ["rgb_camera"] : [],
      "cameraPermissionGranted": permissionGranted,
      "cameraPresent": cameraPresent,
      "hasBackCamera": hasBack,
      "hasFrontCamera": hasFront,
      "totalMemoryMb": totalMemoryMb,
      "availableMemoryMb": totalMemoryMb / 2,
      "lowRamDevice": totalMemoryMb < 1536,
      "memorySufficient": totalMemoryMb >= 512,
      "requiredMemoryMb": 512,
      "deviceModel": "\(UIDevice.current.model) (iOS \(UIDevice.current.systemVersion))",
      "androidSdk": 0,
      "arcoreVersion": nil,
    ]
  }

  private func requestCameraPermission(result: @escaping FlutterResult) {
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    switch status {
    case .authorized:
      result(true)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { granted in
        DispatchQueue.main.async { result(granted) }
      }
    default:
      result(false)
    }
  }

  private func initializeCapture(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
      result(FlutterError(code: "camera_permission_denied", message: "Camera permission has not been granted.", details: nil))
      return
    }

    sessionQueue.async { [weak self] in
      guard let self else { return }
      if self.captureSession != nil {
        DispatchQueue.main.async {
          result(["captureMode": "rgb_camera", "sessionInitialized": true])
        }
        return
      }

      let cameras = self.availableCameras()
      guard let device = cameras.first(where: { $0.position == .back }) ?? cameras.first else {
        DispatchQueue.main.async {
          result(FlutterError(code: "camera_unavailable", message: "No camera hardware was found.", details: nil))
        }
        return
      }

      let session = AVCaptureSession()
      session.beginConfiguration()
      if session.canSetSessionPreset(.hd1280x720) {
        session.sessionPreset = .hd1280x720
      } else {
        session.sessionPreset = .medium
      }

      do {
        let input = try AVCaptureDeviceInput(device: device)
        if session.canAddInput(input) {
          session.addInput(input)
        }
      } catch {
        session.commitConfiguration()
        DispatchQueue.main.async {
          result(FlutterError(code: "camera_initialize_failed", message: error.localizedDescription, details: nil))
        }
        return
      }

      let output = AVCaptureVideoDataOutput()
      output.videoSettings = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ]
      output.alwaysDiscardsLateVideoFrames = true
      output.setSampleBufferDelegate(self, queue: self.sessionQueue)
      if session.canAddOutput(output) {
        session.addOutput(output)
      }
      session.commitConfiguration()

      self.captureSession = session
      if self.motionManager.isDeviceMotionAvailable {
        self.motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        self.motionManager.startDeviceMotionUpdates()
      }

      DispatchQueue.main.async {
        self.previewContainer?.bind(session: session)
      }
      session.startRunning()

      self.emit(["type": "session", "state": "initialized", "captureMode": "rgb_camera", "depthSupported": false])
      self.emit([
        "type": "tracking",
        "state": "TRACKING",
        "reason": "NONE",
        "depthAvailable": false,
        "timestampMs": Int64(Date().timeIntervalSince1970 * 1000),
      ])
      DispatchQueue.main.async {
        result(["captureMode": "rgb_camera", "sessionInitialized": true])
      }
    }
  }

  private func startScan(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let directory = args["projectDirectory"] as? String,
      let projectId = args["projectId"] as? String
    else {
      result(FlutterError(code: "invalid_arguments", message: "projectDirectory and projectId are required.", details: nil))
      return
    }
    let projectName = (args["projectName"] as? String) ?? projectId
    let intervalMs = max(200, min(5000, (args["captureIntervalMs"] as? NSNumber)?.intValue ?? 500))

    sessionQueue.async { [weak self] in
      guard let self else { return }
      let dirUrl = URL(fileURLWithPath: directory, isDirectory: true)
      let imagesUrl = dirUrl.appendingPathComponent("images", isDirectory: true)
      let indexUrl = dirUrl.appendingPathComponent("frames.jsonl")
      do {
        try FileManager.default.createDirectory(at: imagesUrl, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: indexUrl.path, contents: nil)
        self.indexHandle = try FileHandle(forWritingTo: indexUrl)
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "start_scan_failed", message: error.localizedDescription, details: nil))
        }
        return
      }

      self.projectDir = dirUrl
      self.projectId = projectId
      self.projectName = projectName
      self.captureIntervalMs = intervalMs
      self.startWallMs = Int64(Date().timeIntervalSince1970 * 1000)
      self.finishedWallMs = nil
      self.lastCapturedUptime = 0
      self.nextIndex = 1
      self.frameCount = 0
      self.droppedFrames = 0
      self.bytesWritten = 0
      self.lastMeanLuma = 0
      self.finishing = false
      self.active = true
      self.writeMetadata(status: "capturing")
      let progress = self.progressMap()
      self.emit(progress)
      DispatchQueue.main.async { result(progress) }
    }
  }

  func captureOutput(
    _ output: AVCaptureOutput,
    didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard active, !finishing else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if (now - lastCapturedUptime) * 1000.0 < Double(captureIntervalMs) { return }
    if pendingWrites >= maxPendingWrites {
      droppedFrames += 1
      emit(progressMap())
      return
    }
    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
    let context = CIContext()
    guard let cgImage = context.createCGImage(ciImage, from: CGRect(x: 0, y: 0, width: width, height: height)) else {
      return
    }
    let uiImage = UIImage(cgImage: cgImage)
    guard let jpegData = uiImage.jpegData(compressionQuality: 0.90) else { return }

    let idx = nextIndex
    nextIndex += 1
    lastCapturedUptime = now
    let quat = motionManager.deviceMotion?.attitude.quaternion
    let capturedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
    pendingWrites += 1

    writerQueue.async { [weak self] in
      guard let self, let dir = self.projectDir else { return }
      defer {
        self.sessionQueue.async { self.pendingWrites -= 1 }
      }
      let fileName = String(format: "frame_%06d.jpg", idx)
      let fileUrl = dir.appendingPathComponent("images").appendingPathComponent(fileName)
      do {
        try jpegData.write(to: fileUrl, options: .atomic)
        let approxFocal = Double(width) * 0.8660254
        var record: [String: Any] = [
          "index": idx,
          "timestampNs": capturedAtMs * 1_000_000,
          "capturedAtMs": capturedAtMs,
          "captureMode": "rgb_camera",
          "image": "images/\(fileName)",
          "imageWidth": width,
          "imageHeight": height,
          "imageFormat": "BGRA_8888",
          "rotationDegrees": 0,
          "poseSource": "imu",
          "intrinsics": [
            "fx": approxFocal,
            "fy": approxFocal,
            "cx": Double(width) / 2.0,
            "cy": Double(height) / 2.0,
            "width": width,
            "height": height,
            "approximate": true,
          ],
          "depthAvailable": false,
          "quality": ["meanLuma": 128.0],
        ]
        if let q = quat {
          record["orientation"] = [
            "x": q.x,
            "y": q.y,
            "z": q.z,
            "w": q.w,
            "timestampNs": capturedAtMs * 1_000_000,
            "sensor": "CMDeviceMotion",
          ]
        }
        let jsonData = try JSONSerialization.data(withJSONObject: record)
        if let line = String(data: jsonData, encoding: .utf8),
           let lineData = (line + "\n").data(using: .utf8)
        {
          try self.indexHandle?.write(contentsOf: lineData)
        }
        self.sessionQueue.async {
          self.frameCount += 1
          self.bytesWritten += Int64(jpegData.count)
          self.emit(self.progressMap())
        }
      } catch {
        self.emit(["type": "error", "code": "frame_write_failed", "message": error.localizedDescription])
      }
    }
  }

  private func finishOrStop(requestedStatus: String, result: @escaping FlutterResult) {
    sessionQueue.async { [weak self] in
      guard let self else { return }
      self.active = false
      self.finishing = true
      self.writerQueue.async {
        try? self.indexHandle?.close()
        self.indexHandle = nil
        self.sessionQueue.async {
          let finalStatus = (requestedStatus == "captured" && self.frameCount == 0) ? "empty" : requestedStatus
          self.finishedWallMs = Int64(Date().timeIntervalSince1970 * 1000)
          self.writeMetadata(status: finalStatus)
          let summary: [String: Any?] = [
            "status": finalStatus,
            "frameCount": self.frameCount,
            "droppedFrames": self.droppedFrames,
            "depthUnavailableFrames": 0,
            "durationMs": self.startWallMs == 0 ? 0 : (self.finishedWallMs ?? self.startWallMs) - self.startWallMs,
            "bytesWritten": self.bytesWritten,
          ]
          self.emit(["type": "session", "state": "finished", "status": finalStatus, "frameCount": self.frameCount])
          DispatchQueue.main.async { result(summary) }
        }
      }
    }
  }

  private func disposeSession() {
    sessionQueue.async { [weak self] in
      guard let self else { return }
      self.active = false
      self.captureSession?.stopRunning()
      self.captureSession = nil
      self.motionManager.stopDeviceMotionUpdates()
      try? self.indexHandle?.close()
      self.indexHandle = nil
    }
  }

  private func progressMap() -> [String: Any?] {
    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
    let elapsed = startWallMs == 0 ? 0 : (finishedWallMs ?? nowMs) - startWallMs
    return [
      "type": "capture",
      "isActive": active,
      "frameCount": frameCount,
      "droppedFrames": droppedFrames,
      "depthUnavailableFrames": 0,
      "bytesWritten": bytesWritten,
      "elapsedMs": elapsed,
      "meanLuma": lastMeanLuma,
      "depthValidRatio": 0.0,
      "captureIntervalMs": captureIntervalMs,
      "pointCloudCount": 0,
    ]
  }

  private func writeMetadata(status: String) {
    guard let dir = projectDir else { return }
    let meta: [String: Any] = [
      "schemaVersion": 1,
      "projectId": projectId,
      "name": projectName,
      "status": status,
      "captureMode": "rgb_camera",
      "startedAtMs": startWallMs,
      "finishedAtMs": finishedWallMs ?? NSNull(),
      "captureIntervalMs": captureIntervalMs,
      "frameCount": frameCount,
      "droppedFrames": droppedFrames,
      "depthAvailable": false,
      "storage": ["images": "images/", "index": "frames.jsonl"],
    ]
    if let data = try? JSONSerialization.data(withJSONObject: meta) {
      try? data.write(to: dir.appendingPathComponent("metadata.json"), options: .atomic)
    }
  }
}

final class IosCameraPreviewFactory: NSObject, FlutterPlatformViewFactory {
  private weak var plugin: ScannerPlugin?

  init(plugin: ScannerPlugin) {
    self.plugin = plugin
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    IosCameraPreviewPlatformView(frame: frame, plugin: plugin)
  }
}

final class IosCameraPreviewPlatformView: NSObject, FlutterPlatformView {
  private let container: CameraPreviewContainerView
  private weak var plugin: ScannerPlugin?

  init(frame: CGRect, plugin: ScannerPlugin?) {
    self.container = CameraPreviewContainerView(frame: frame)
    self.plugin = plugin
    super.init()
    plugin?.attachPreview(container)
  }

  func view() -> UIView {
    container
  }

  deinit {
    plugin?.detachPreview(container)
  }
}

final class CameraPreviewContainerView: UIView {
  private var previewLayer: AVCaptureVideoPreviewLayer?

  func bind(session: AVCaptureSession) {
    if previewLayer?.session === session { return }
    previewLayer?.removeFromSuperlayer()
    let layer = AVCaptureVideoPreviewLayer(session: session)
    layer.videoGravity = .resizeAspectFill
    layer.frame = bounds
    self.layer.addSublayer(layer)
    previewLayer = layer
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    previewLayer?.frame = bounds
  }
}
