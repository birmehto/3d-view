import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/platform/scanner_bridge.dart';
import '../../../core/platform/scanner_models.dart';
import '../../projects/domain/scan_project.dart';

/// Scanner-feature facade over the platform bridge. Keeps presentation and
/// application code free of MethodChannel details.
class ScannerRepository {
  ScannerRepository(this._bridge);

  final ScannerBridge _bridge;

  Stream<ScannerEvent> get events => _bridge.events;

  Future<void> initialize(CaptureMode mode) => _bridge.initialize(mode);

  Future<ScanProgress> start(
    ScanProject project, {
    int captureIntervalMs = 500,
  }) {
    return _bridge.startScan(
      projectDirectory: project.storagePath,
      projectId: project.id,
      projectName: project.name,
      captureIntervalMs: captureIntervalMs,
    );
  }

  Future<ScanProgress> pause() => _bridge.pauseScan();

  Future<ScanProgress> resume() => _bridge.resumeScan();

  Future<ScanSummary> finish() => _bridge.finishScan();

  Future<ScanSummary> stop() => _bridge.stopScan();

  Future<void> disposeSession() => _bridge.disposeSession();
}

final scannerRepositoryProvider = Provider<ScannerRepository>(
  (ref) => ScannerRepository(ref.watch(scannerBridgeProvider)),
);
