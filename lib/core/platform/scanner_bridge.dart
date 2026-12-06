import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'scanner_models.dart';

/// Thin typed wrapper around the native capture channels.
///
/// Large assets never cross this boundary: native code writes frames to the
/// project directory and only counters/status travel through the channels.
class ScannerBridge {
  ScannerBridge({MethodChannel? methodChannel, EventChannel? eventChannel})
    : _methodChannel =
          methodChannel ?? const MethodChannel('com.example.scanner/scanner'),
      _eventChannel =
          eventChannel ?? const EventChannel('com.example.scanner/events');

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  static bool get _isMobileNative =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  Stream<ScannerEvent> get events {
    if (!_isMobileNative) return Stream<ScannerEvent>.empty();
    return _eventChannel.receiveBroadcastStream().map((dynamic event) {
      if (event is Map) {
        return ScannerEvent.fromMap(Map<Object?, Object?>.from(event));
      }
      return UnknownScannerEvent(event.runtimeType.toString());
    });
  }

  Future<ScannerCapabilities> checkCapabilities() async {
    if (!_isMobileNative) {
      return ScannerCapabilities.unavailable(
        'Live camera scanning requires an Android or iOS device. '
        'You can still view 3D models or create a sample 3D scan from Home.',
      );
    }
    try {
      final result = await _methodChannel.invokeMethod<Map<Object?, Object?>>(
        'checkCapabilities',
      );
      return ScannerCapabilities.fromMap(result ?? const {});
    } on PlatformException catch (error) {
      return ScannerCapabilities.unavailable(
        error.message ?? 'Capability check failed (${error.code}).',
      );
    } on MissingPluginException {
      return ScannerCapabilities.unavailable(
        'The native scanner is not available in this build.',
      );
    }
  }

  Future<bool> requestCameraPermission() async {
    if (!_isMobileNative) return false;
    return await _invoke<bool>('requestCameraPermission') ?? false;
  }

  /// Opens the Play Store install/update flow. Returns the ARCore install
  /// status name; the caller should re-check capabilities afterwards.
  Future<String?> requestArCoreInstall() async {
    final result = await _invoke<Map<Object?, Object?>>('requestArCoreInstall');
    return result?['status']?.toString();
  }

  Future<void> initialize(CaptureMode mode) =>
      _invoke<void>('initialize', {'captureMode': mode.nativeValue});

  Future<ScanProgress> startScan({
    required String projectDirectory,
    required String projectId,
    required String projectName,
    int captureIntervalMs = 500,
  }) async {
    final result = await _invoke<Map<Object?, Object?>>('startScan', {
      'projectDirectory': projectDirectory,
      'projectId': projectId,
      'projectName': projectName,
      'captureIntervalMs': captureIntervalMs,
    });
    return ScanProgress.fromMap(result ?? const {});
  }

  Future<ScanProgress> pauseScan() async {
    final result = await _invoke<Map<Object?, Object?>>('pauseScan');
    return ScanProgress.fromMap(result ?? const {});
  }

  Future<ScanProgress> resumeScan() async {
    final result = await _invoke<Map<Object?, Object?>>('resumeScan');
    return ScanProgress.fromMap(result ?? const {});
  }

  Future<ScanSummary> finishScan() async {
    final result = await _invoke<Map<Object?, Object?>>('finishScan');
    return ScanSummary.fromMap(result ?? const {});
  }

  Future<ScanSummary> stopScan() async {
    final result = await _invoke<Map<Object?, Object?>>('stopScan');
    return ScanSummary.fromMap(result ?? const {});
  }

  Future<ScanProgress> getScanProgress() async {
    final result = await _invoke<Map<Object?, Object?>>('getScanProgress');
    return ScanProgress.fromMap(result ?? const {});
  }

  Future<void> disposeSession() => _invoke<void>('disposeSession');

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    if (!_isMobileNative) {
      throw const ScannerException(
        'unsupported_platform',
        'Live camera capture requires an Android or iOS device.',
      );
    }
    try {
      return await _methodChannel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      throw ScannerException(
        error.code,
        error.message ?? 'Native scanner error.',
        details: error.details?.toString(),
      );
    } on MissingPluginException {
      throw const ScannerException(
        'native_unavailable',
        'The native scanner is not available in this build.',
      );
    }
  }
}

final scannerBridgeProvider = Provider<ScannerBridge>((ref) => ScannerBridge());
