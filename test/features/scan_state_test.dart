import 'package:flutter_test/flutter_test.dart';

import 'package:dd/features/projects/domain/scan_project.dart';
import 'package:dd/features/scanner/domain/scan_state.dart';

void main() {
  group('ScanProject', () {
    final project = ScanProject(
      id: 'scan_1',
      name: 'Desk toy',
      createdAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(1700000060000),
      status: ProjectStatus.captured,
      frameCount: 90,
      storagePath: '/data/app/projects/scan_1',
    );

    test('round-trips through the SQLite map', () {
      final restored = ScanProject.fromMap(project.toMap());

      expect(restored.id, project.id);
      expect(restored.name, project.name);
      expect(restored.status, ProjectStatus.captured);
      expect(restored.frameCount, 90);
      expect(restored.createdAt, project.createdAt);
    });

    test('parses known statuses and falls back to capturing', () {
      expect(ProjectStatus.parse('interrupted'), ProjectStatus.interrupted);
      expect(ProjectStatus.parse('failed'), ProjectStatus.failed);
      expect(ProjectStatus.parse('something_new'), ProjectStatus.capturing);
      expect(ProjectStatus.captured.hasUsableCapture, isTrue);
      expect(ProjectStatus.interrupted.hasUsableCapture, isFalse);
    });
  });

  group('ScanState', () {
    test('reports tracking and pause guidance', () {
      const tracking = ScanState(
        phase: ScanPhase.scanning,
        trackingState: 'TRACKING',
      );
      expect(tracking.isTracking, isTrue);
      expect(tracking.canFinish, isTrue);
      expect(tracking.guidance, contains('Move slowly around'));

      final paused = tracking.copyWith(phase: ScanPhase.paused);
      expect(paused.guidance, contains('paused'));
    });

    test('explains tracking failure reasons', () {
      const dark = ScanState(
        trackingState: 'PAUSED',
        trackingReason: 'INSUFFICIENT_LIGHT',
      );
      const motion = ScanState(
        trackingState: 'PAUSED',
        trackingReason: 'EXCESSIVE_MOTION',
      );

      expect(dark.guidance, 'Move to a brighter area.');
      expect(motion.guidance, 'Move more slowly.');
    });

    test('clearTrackingReason removes a stale reason', () {
      const state = ScanState(trackingReason: 'EXCESSIVE_MOTION');
      final cleared = state.copyWith(clearTrackingReason: true);
      expect(cleared.trackingReason, isNull);
    });
  });
}
