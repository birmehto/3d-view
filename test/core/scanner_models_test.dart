import 'package:flutter_test/flutter_test.dart';

import 'package:dd/core/platform/scanner_models.dart';

ScannerCapabilities _capabilities({
  ArCoreStatus status = ArCoreStatus.installed,
  CaptureMode mode = CaptureMode.depthAr,
  bool depth = true,
  bool permission = true,
  bool memory = true,
  int totalMemoryMb = 4096,
  int requiredMemoryMb = 3072,
}) {
  return ScannerCapabilities(
    arcoreStatus: status,
    arcoreAvailable: status.isSupported,
    arcoreInstalled: status == ArCoreStatus.installed,
    depthSupported: depth,
    depthProbeError: null,
    captureMode: mode,
    cameraPermissionGranted: permission,
    cameraPresent: true,
    totalMemoryMb: totalMemoryMb,
    availableMemoryMb: 2048,
    lowRamDevice: false,
    memorySufficient: memory,
    requiredMemoryMb: requiredMemoryMb,
    deviceModel: 'Test device',
    androidSdk: 34,
    arcoreVersion: '1.57.0',
  );
}

void main() {
  group('ScannerCapabilities', () {
    test('parses the native capability map', () {
      final caps = ScannerCapabilities.fromMap({
        'arcoreStatus': 'SUPPORTED_INSTALLED',
        'arcoreAvailable': true,
        'arcoreInstalled': true,
        'depthSupported': true,
        'depthProbeError': null,
        'captureMode': 'depth_ar',
        'cameraPermissionGranted': true,
        'cameraPresent': true,
        'totalMemoryMb': 6144,
        'availableMemoryMb': 2048,
        'lowRamDevice': false,
        'memorySufficient': true,
        'requiredMemoryMb': 3072,
        'deviceModel': 'samsung SM-S911B',
        'androidSdk': 34,
        'arcoreVersion': '1.57.0',
      });

      expect(caps.arcoreStatus, ArCoreStatus.installed);
      expect(caps.captureMode, CaptureMode.depthAr);
      expect(caps.canScan, isTrue);
      expect(caps.blockingReason, isNull);
      expect(caps.deviceModel, 'samsung SM-S911B');
      expect(caps.availableModes, [CaptureMode.depthAr]);
    });

    test('parses availableModes and hardware flags when provided', () {
      final caps = ScannerCapabilities.fromMap({
        'arcoreStatus': 'SUPPORTED_INSTALLED',
        'arcoreAvailable': true,
        'arcoreInstalled': true,
        'arcoreSessionUsable': true,
        'depthSupported': true,
        'captureMode': 'depth_ar',
        'availableModes': ['depth_ar', 'rgb_ar', 'rgb_camera'],
        'cameraPermissionGranted': true,
        'cameraPresent': true,
        'hasBackCamera': true,
        'hasFrontCamera': true,
        'memorySufficient': true,
      });

      expect(caps.availableModes, [
        CaptureMode.depthAr,
        CaptureMode.rgbAr,
        CaptureMode.rgbCamera,
      ]);
      expect(caps.hasFrontCamera, isTrue);
      expect(caps.arcoreSessionUsable, isTrue);
    });

    test('falls back to ARCore RGB when depth is unsupported', () {
      final caps = _capabilities(
        mode: CaptureMode.rgbAr,
        depth: false,
        requiredMemoryMb: 1024,
      );

      expect(caps.depthSupported, isFalse);
      expect(caps.canScan, isTrue);
      expect(caps.blockingReason, isNull);
      expect(caps.captureWarning, contains('Depth API is unavailable'));
    });

    test('falls back to CameraX on devices without ARCore', () {
      final caps = _capabilities(
        status: ArCoreStatus.unsupported,
        mode: CaptureMode.rgbCamera,
        depth: false,
        requiredMemoryMb: 1024,
      );

      expect(caps.arcoreStatus.isSupported, isFalse);
      expect(caps.canScan, isTrue);
      expect(caps.blockingReason, isNull);
      expect(caps.captureWarning, contains('ARCore is unavailable'));
    });

    test('blocks scanning without permission, memory or camera', () {
      expect(
        _capabilities(permission: false).blockingReason,
        contains('Camera permission'),
      );
      expect(
        _capabilities(memory: false, totalMemoryMb: 2048).blockingReason,
        contains('2048 MB RAM'),
      );
    });

    test('unknown depth with ARCore still allows RGB capture', () {
      final caps = ScannerCapabilities.fromMap({
        'arcoreStatus': 'SUPPORTED_INSTALLED',
        'arcoreInstalled': true,
        'cameraPresent': true,
        'cameraPermissionGranted': true,
        'memorySufficient': true,
        'captureMode': 'rgb_ar',
      });

      expect(caps.depthSupported, isNull);
      expect(caps.canScan, isTrue);
      expect(caps.blockingReason, isNull);
    });

    test('parses an unavailable platform as non-scannable', () {
      final caps = ScannerCapabilities.unavailable('Android only');
      expect(caps.captureMode, CaptureMode.none);
      expect(caps.canScan, isFalse);
      expect(caps.blockingReason, 'Android only');
    });
  });

  group('CaptureMode', () {
    test('maps native values and flags depth support', () {
      expect(CaptureMode.parse('depth_ar'), CaptureMode.depthAr);
      expect(CaptureMode.parse('rgb_ar'), CaptureMode.rgbAr);
      expect(CaptureMode.parse('rgb_camera'), CaptureMode.rgbCamera);
      expect(CaptureMode.parse('none'), CaptureMode.none);
      expect(CaptureMode.parse(null), CaptureMode.none);
      expect(CaptureMode.depthAr.hasDepth, isTrue);
      expect(CaptureMode.rgbAr.hasDepth, isFalse);
      expect(CaptureMode.rgbCamera.hasDepth, isFalse);
      expect(CaptureMode.rgbCamera.nativeValue, 'rgb_camera');
    });
  });

  group('ScanProgress', () {
    test('parses counters and derives elapsed duration', () {
      final progress = ScanProgress.fromMap({
        'isActive': true,
        'frameCount': 42,
        'droppedFrames': 3,
        'depthUnavailableFrames': 1,
        'bytesWritten': 1048576,
        'elapsedMs': 65000,
        'meanLuma': 96.5,
        'depthValidRatio': 0.72,
        'captureIntervalMs': 500,
      });

      expect(progress.frameCount, 42);
      expect(progress.elapsed, const Duration(milliseconds: 65000));
      expect(progress.depthValidRatio, 0.72);
      expect(progress.isActive, isTrue);
    });

    test('copyWith replaces only provided values', () {
      const progress = ScanProgress(frameCount: 1, elapsedMs: 100);
      final updated = progress.copyWith(frameCount: 2);

      expect(updated.frameCount, 2);
      expect(updated.elapsedMs, 100);
      expect(updated.isActive, isFalse);
    });
  });

  test('ScanSummary parses the finish result', () {
    final summary = ScanSummary.fromMap({
      'status': 'captured',
      'frameCount': 120,
      'droppedFrames': 2,
      'depthUnavailableFrames': 0,
      'durationMs': 60000,
      'bytesWritten': 4096,
    });

    expect(summary.status, 'captured');
    expect(summary.frameCount, 120);
    expect(summary.duration, const Duration(minutes: 1));
  });

  group('ScannerEvent', () {
    test('parses tracking, capture, session and error events', () {
      final tracking = ScannerEvent.fromMap({
        'type': 'tracking',
        'state': 'PAUSED',
        'reason': 'INSUFFICIENT_LIGHT',
        'depthAvailable': true,
        'timestampMs': 123,
      });
      final capture = ScannerEvent.fromMap({
        'type': 'capture',
        'frameCount': 7,
      });
      final session = ScannerEvent.fromMap({
        'type': 'session',
        'state': 'resumed',
        'depthSupported': true,
      });
      final error = ScannerEvent.fromMap({
        'type': 'error',
        'code': 'camera_unavailable',
        'message': 'Camera lost',
      });

      expect(tracking, isA<TrackingEvent>());
      expect((tracking as TrackingEvent).reason, 'INSUFFICIENT_LIGHT');
      expect(tracking.depthAvailable, isTrue);
      expect((capture as CaptureEvent).progress.frameCount, 7);
      expect((session as SessionEvent).depthSupported, isTrue);
      expect((error as ScannerErrorEvent).code, 'camera_unavailable');
    });

    test('keeps unknown event types non-fatal', () {
      final event = ScannerEvent.fromMap({'type': 'future_event'});
      expect(event, isA<UnknownScannerEvent>());
      expect((event as UnknownScannerEvent).type, 'future_event');
    });
  });
}
