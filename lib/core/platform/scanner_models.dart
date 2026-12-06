/// Typed values exchanged with the Android capture engine.
///
/// The native side sends maps over a MethodChannel/EventChannel; parsing is
/// centralized here so the rest of the app never touches raw platform data.
library;

int _asInt(Object? value) => (value as num?)?.toInt() ?? 0;
double _asDouble(Object? value) => (value as num?)?.toDouble() ?? 0.0;
bool _asBool(Object? value) => value == true;
String? _asString(Object? value) => value is String ? value : null;

enum ArCoreStatus {
  installed,
  notInstalled,
  outdated,
  unsupported,
  unknown;

  static ArCoreStatus parse(Object? raw) {
    return switch (raw?.toString()) {
      'SUPPORTED_INSTALLED' => ArCoreStatus.installed,
      'SUPPORTED_NOT_INSTALLED' => ArCoreStatus.notInstalled,
      'SUPPORTED_APK_TOO_OLD' => ArCoreStatus.outdated,
      'UNSUPPORTED_DEVICE_NOT_CAPABLE' => ArCoreStatus.unsupported,
      _ => ArCoreStatus.unknown,
    };
  }

  bool get isSupported =>
      this == ArCoreStatus.installed ||
      this == ArCoreStatus.notInstalled ||
      this == ArCoreStatus.outdated;
}

/// How frames will be captured on this device.
///
/// Depth is optional: devices without ARCore or the Depth API still capture
/// RGB frames so the app is usable everywhere. Only `depthAr` produces metric
/// depth; the other modes rely on photogrammetry in a later milestone.
enum CaptureMode {
  depthAr,
  rgbAr,
  rgbCamera,
  none;

  static CaptureMode parse(Object? raw) {
    return switch (raw?.toString()) {
      'depth_ar' => CaptureMode.depthAr,
      'rgb_ar' => CaptureMode.rgbAr,
      'rgb_camera' => CaptureMode.rgbCamera,
      _ => CaptureMode.none,
    };
  }

  String get nativeValue => switch (this) {
    CaptureMode.depthAr => 'depth_ar',
    CaptureMode.rgbAr => 'rgb_ar',
    CaptureMode.rgbCamera => 'rgb_camera',
    CaptureMode.none => 'none',
  };

  String get label => switch (this) {
    CaptureMode.depthAr => 'RGB + depth (ARCore)',
    CaptureMode.rgbAr => 'RGB + ARCore tracking',
    CaptureMode.rgbCamera => 'RGB only (camera + motion)',
    CaptureMode.none => 'Unavailable',
  };

  String get description => switch (this) {
    CaptureMode.depthAr =>
      'ARCore tracking and Depth API give metric depth for every frame.',
    CaptureMode.rgbAr =>
      'ARCore tracks the camera pose. This device has no Depth API, so '
          'geometry will come from photogrammetry later.',
    CaptureMode.rgbCamera =>
      'No ARCore on this device. RGB frames and device orientation are '
          'captured; geometry will come from photogrammetry later.',
    CaptureMode.none => 'No usable camera was found.',
  };

  bool get canScan => this != CaptureMode.none;
  bool get hasDepth => this == CaptureMode.depthAr;
  bool get usesArCore =>
      this == CaptureMode.depthAr || this == CaptureMode.rgbAr;
}

List<CaptureMode> _parseModes(Object? raw, CaptureMode primary) {
  if (raw is List) {
    final parsed = raw
        .map(CaptureMode.parse)
        .where((m) => m != CaptureMode.none)
        .toList(growable: false);
    if (parsed.isNotEmpty) return parsed;
  }
  return primary.canScan ? [primary] : const [];
}
/// only considered available when ARCore reports DepthMode.AUTOMATIC support.
/// Runtime device report. Nothing is assumed about the device model: depth is
/// only considered available when ARCore reports DepthMode.AUTOMATIC support.
class ScannerCapabilities {
  const ScannerCapabilities({
    required this.arcoreStatus,
    required this.arcoreAvailable,
    required this.arcoreInstalled,
    required this.depthSupported,
    required this.depthProbeError,
    required this.captureMode,
    required this.cameraPermissionGranted,
    required this.cameraPresent,
    required this.totalMemoryMb,
    required this.availableMemoryMb,
    required this.lowRamDevice,
    required this.memorySufficient,
    required this.requiredMemoryMb,
    required this.deviceModel,
    required this.androidSdk,
    required this.arcoreVersion,
    this.arcoreSessionUsable = true,
    this.availableModes = const [],
    this.hasBackCamera = true,
    this.hasFrontCamera = false,
    this.platformMessage,
  });

  factory ScannerCapabilities.fromMap(Map<Object?, Object?> map) {
    final depth = map['depthSupported'];
    final captureMode = CaptureMode.parse(map['captureMode']);
    return ScannerCapabilities(
      arcoreStatus: ArCoreStatus.parse(map['arcoreStatus']),
      arcoreAvailable: _asBool(map['arcoreAvailable']),
      arcoreInstalled: _asBool(map['arcoreInstalled']),
      arcoreSessionUsable: map['arcoreSessionUsable'] is bool
          ? map['arcoreSessionUsable'] as bool
          : _asBool(map['arcoreInstalled']),
      depthSupported: depth is bool ? depth : null,
      depthProbeError: _asString(map['depthProbeError']),
      captureMode: captureMode,
      availableModes: _parseModes(map['availableModes'], captureMode),
      cameraPermissionGranted: _asBool(map['cameraPermissionGranted']),
      cameraPresent: _asBool(map['cameraPresent']),
      hasBackCamera: map['hasBackCamera'] is bool
          ? map['hasBackCamera'] as bool
          : _asBool(map['cameraPresent']),
      hasFrontCamera: _asBool(map['hasFrontCamera']),
      totalMemoryMb: _asInt(map['totalMemoryMb']),
      availableMemoryMb: _asInt(map['availableMemoryMb']),
      lowRamDevice: _asBool(map['lowRamDevice']),
      memorySufficient: _asBool(map['memorySufficient']),
      requiredMemoryMb: _asInt(map['requiredMemoryMb']),
      deviceModel: _asString(map['deviceModel']) ?? 'Unknown device',
      androidSdk: _asInt(map['androidSdk']),
      arcoreVersion: _asString(map['arcoreVersion']),
    );
  }

  factory ScannerCapabilities.unavailable(String message) {
    return ScannerCapabilities(
      arcoreStatus: ArCoreStatus.unknown,
      arcoreAvailable: false,
      arcoreInstalled: false,
      arcoreSessionUsable: false,
      depthSupported: null,
      depthProbeError: null,
      captureMode: CaptureMode.none,
      availableModes: const [],
      cameraPermissionGranted: false,
      cameraPresent: false,
      hasBackCamera: false,
      hasFrontCamera: false,
      totalMemoryMb: 0,
      availableMemoryMb: 0,
      lowRamDevice: false,
      memorySufficient: false,
      requiredMemoryMb: 0,
      deviceModel: 'Unknown device',
      androidSdk: 0,
      arcoreVersion: null,
      platformMessage: message,
    );
  }

  final ArCoreStatus arcoreStatus;
  final bool arcoreAvailable;
  final bool arcoreInstalled;
  final bool arcoreSessionUsable;
  final bool? depthSupported;
  final String? depthProbeError;
  final CaptureMode captureMode;
  final List<CaptureMode> availableModes;
  final bool cameraPermissionGranted;
  final bool cameraPresent;
  final bool hasBackCamera;
  final bool hasFrontCamera;
  final int totalMemoryMb;
  final int availableMemoryMb;
  final bool lowRamDevice;
  final bool memorySufficient;
  final int requiredMemoryMb;
  final String deviceModel;
  final int androidSdk;
  final String? arcoreVersion;
  final String? platformMessage;

  bool get needsCameraPermission => cameraPresent && !cameraPermissionGranted;

  bool get canScan =>
      captureMode.canScan &&
      cameraPresent &&
      memorySufficient &&
      cameraPermissionGranted;

  /// Null when scanning can start, otherwise a user-facing explanation.
  String? get blockingReason {
    if (platformMessage != null) return platformMessage;
    if (!cameraPresent) return 'No camera was found on this device.';
    if (!memorySufficient) {
      return 'This device has $totalMemoryMb MB RAM. At least '
          '$requiredMemoryMb MB is needed for ${captureMode.label.toLowerCase()}.';
    }
    if (!cameraPermissionGranted) {
      return 'Camera permission is required to scan.';
    }
    if (!captureMode.canScan) {
      return 'No usable capture mode was found on this device.';
    }
    return null;
  }

  /// A non-blocking note shown when capture is available but not metric.
  String? get captureWarning {
    if (blockingReason != null) return null;
    return switch (captureMode) {
      CaptureMode.depthAr => null,
      CaptureMode.rgbAr =>
        'Depth API is unavailable. Frames will include ARCore poses but no '
            'depth; reconstruction will use photogrammetry.',
      CaptureMode.rgbCamera =>
        'ARCore is unavailable. Frames will include device orientation but no '
            'camera pose or depth; reconstruction will use photogrammetry.',
      CaptureMode.none => null,
    };
  }
}

class ScanProgress {
  const ScanProgress({
    this.isActive = false,
    this.frameCount = 0,
    this.droppedFrames = 0,
    this.depthUnavailableFrames = 0,
    this.bytesWritten = 0,
    this.elapsedMs = 0,
    this.meanLuma = 0,
    this.depthValidRatio = 0,
    this.captureIntervalMs = 500,
    this.pointCloudCount = 0,
  });

  factory ScanProgress.fromMap(Map<Object?, Object?> map) {
    return ScanProgress(
      isActive: _asBool(map['isActive']),
      frameCount: _asInt(map['frameCount']),
      droppedFrames: _asInt(map['droppedFrames']),
      depthUnavailableFrames: _asInt(map['depthUnavailableFrames']),
      bytesWritten: _asInt(map['bytesWritten']),
      elapsedMs: _asInt(map['elapsedMs']),
      meanLuma: _asDouble(map['meanLuma']),
      depthValidRatio: _asDouble(map['depthValidRatio']),
      captureIntervalMs: _asInt(map['captureIntervalMs']),
      pointCloudCount: _asInt(map['pointCloudCount']),
    );
  }

  final bool isActive;
  final int frameCount;
  final int droppedFrames;
  final int depthUnavailableFrames;
  final int bytesWritten;
  final int elapsedMs;
  final double meanLuma;
  final double depthValidRatio;
  final int captureIntervalMs;
  final int pointCloudCount;

  Duration get elapsed => Duration(milliseconds: elapsedMs);

  ScanProgress copyWith({
    bool? isActive,
    int? frameCount,
    int? droppedFrames,
    int? depthUnavailableFrames,
    int? bytesWritten,
    int? elapsedMs,
    double? meanLuma,
    double? depthValidRatio,
    int? captureIntervalMs,
    int? pointCloudCount,
  }) {
    return ScanProgress(
      isActive: isActive ?? this.isActive,
      frameCount: frameCount ?? this.frameCount,
      droppedFrames: droppedFrames ?? this.droppedFrames,
      depthUnavailableFrames:
          depthUnavailableFrames ?? this.depthUnavailableFrames,
      bytesWritten: bytesWritten ?? this.bytesWritten,
      elapsedMs: elapsedMs ?? this.elapsedMs,
      meanLuma: meanLuma ?? this.meanLuma,
      depthValidRatio: depthValidRatio ?? this.depthValidRatio,
      captureIntervalMs: captureIntervalMs ?? this.captureIntervalMs,
      pointCloudCount: pointCloudCount ?? this.pointCloudCount,
    );
  }
}

class ScanSummary {
  const ScanSummary({
    required this.status,
    required this.frameCount,
    required this.droppedFrames,
    required this.depthUnavailableFrames,
    required this.durationMs,
    required this.bytesWritten,
  });

  factory ScanSummary.fromMap(Map<Object?, Object?> map) {
    return ScanSummary(
      status: _asString(map['status']) ?? 'unknown',
      frameCount: _asInt(map['frameCount']),
      droppedFrames: _asInt(map['droppedFrames']),
      depthUnavailableFrames: _asInt(map['depthUnavailableFrames']),
      durationMs: _asInt(map['durationMs']),
      bytesWritten: _asInt(map['bytesWritten']),
    );
  }

  final String status;
  final int frameCount;
  final int droppedFrames;
  final int depthUnavailableFrames;
  final int durationMs;
  final int bytesWritten;

  Duration get duration => Duration(milliseconds: durationMs);
}

sealed class ScannerEvent {
  const ScannerEvent();

  static ScannerEvent fromMap(Map<Object?, Object?> map) {
    return switch (map['type']) {
      'tracking' => TrackingEvent(
        state: _asString(map['state']) ?? 'UNKNOWN',
        reason: _asString(map['reason']),
        depthAvailable: _asBool(map['depthAvailable']),
        timestampMs: _asInt(map['timestampMs']),
      ),
      'capture' => CaptureEvent(ScanProgress.fromMap(map)),
      'session' => SessionEvent(
        state: _asString(map['state']) ?? 'unknown',
        depthSupported: map['depthSupported'] is bool
            ? map['depthSupported'] as bool
            : null,
        message: _asString(map['message']),
      ),
      'error' => ScannerErrorEvent(
        code: _asString(map['code']) ?? 'unknown',
        message: _asString(map['message']) ?? 'Unknown native scanner error.',
      ),
      final other => UnknownScannerEvent(other?.toString() ?? 'unknown'),
    };
  }
}

final class TrackingEvent extends ScannerEvent {
  const TrackingEvent({
    required this.state,
    required this.reason,
    required this.depthAvailable,
    required this.timestampMs,
  });

  final String state;
  final String? reason;
  final bool depthAvailable;
  final int timestampMs;
}

final class CaptureEvent extends ScannerEvent {
  const CaptureEvent(this.progress);

  final ScanProgress progress;
}

final class SessionEvent extends ScannerEvent {
  const SessionEvent({required this.state, this.depthSupported, this.message});

  final String state;
  final bool? depthSupported;
  final String? message;
}

final class ScannerErrorEvent extends ScannerEvent {
  const ScannerErrorEvent({required this.code, required this.message});

  final String code;
  final String message;
}

final class UnknownScannerEvent extends ScannerEvent {
  const UnknownScannerEvent(this.type);

  final String type;
}

class ScannerException implements Exception {
  const ScannerException(this.code, this.message, {this.details});

  final String code;
  final String message;
  final String? details;

  @override
  String toString() => 'ScannerException($code): $message';
}
