import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/platform/scanner_models.dart';
import '../../projects/application/projects_controller.dart';
import '../../projects/data/project_repository.dart';
import '../../projects/domain/scan_project.dart';
import '../data/scanner_repository.dart';
import '../domain/scan_state.dart';

final scanControllerProvider =
    NotifierProvider.autoDispose<ScanController, ScanState>(ScanController.new);

class ScanController extends Notifier<ScanState> {
  late ScannerRepository _repository;
  StreamSubscription<ScannerEvent>? _subscription;
  ScanProject? _project;

  @override
  ScanState build() {
    _repository = ref.read(scannerRepositoryProvider);
    ref.onDispose(() {
      _subscription?.cancel();
      unawaited(_repository.disposeSession());
    });
    return const ScanState();
  }

  Future<void> initialize(ScanProject project) async {
    if (state.phase != ScanPhase.idle) return;
    _project = project;
    state = state.copyWith(
      phase: ScanPhase.initializing,
      captureMode: project.captureMode,
      clearError: true,
    );

    try {
      _subscription = _repository.events.listen(
        _handleEvent,
        onError: (Object error) {
          if (ref.mounted) {
            state = state.copyWith(errorMessage: _message(error));
          }
        },
      );

      await _repository.initialize(project.captureMode);
      final progress = await _repository.start(project);
      if (!ref.mounted) return;
      state = state.copyWith(phase: ScanPhase.scanning, progress: progress);
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        phase: ScanPhase.error,
        errorMessage: _message(error),
      );
    }
  }

  /// Falls back to CameraX/AVFoundation standard RGB mode if ARCore fails
  /// to initialize on a particular device at runtime.
  Future<void> fallbackToStandardCamera() async {
    final project = _project;
    if (project == null) return;
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _repository.disposeSession();
    } catch (_) {}

    final updated = ScanProject(
      id: project.id,
      name: project.name,
      createdAt: project.createdAt,
      updatedAt: DateTime.now(),
      status: project.status,
      frameCount: project.frameCount,
      storagePath: project.storagePath,
      captureMode: CaptureMode.rgbCamera,
      thumbnailPath: project.thumbnailPath,
    );
    await ref
        .read(projectRepositoryProvider)
        .updateCaptureMode(project.id, CaptureMode.rgbCamera);
    ref.invalidate(projectByIdProvider(project.id));
    ref.invalidate(projectsProvider);

    state = const ScanState();
    await initialize(updated);
  }

  Future<void> togglePause() async {
    if (state.phase == ScanPhase.scanning) {
      state = state.copyWith(phase: ScanPhase.paused);
      try {
        final progress = await _repository.pause();
        if (ref.mounted) state = state.copyWith(progress: progress);
      } catch (error) {
        if (!ref.mounted) return;
        state = state.copyWith(
          phase: ScanPhase.scanning,
          errorMessage: _message(error),
        );
      }
      return;
    }

    if (state.phase == ScanPhase.paused) {
      state = state.copyWith(phase: ScanPhase.scanning);
      try {
        final progress = await _repository.resume();
        if (ref.mounted) state = state.copyWith(progress: progress);
      } catch (error) {
        if (!ref.mounted) return;
        state = state.copyWith(
          phase: ScanPhase.paused,
          errorMessage: _message(error),
        );
      }
    }
  }

  Future<ScanSummary?> finish() async {
    if (!state.canFinish) return null;
    state = state.copyWith(phase: ScanPhase.finishing, clearError: true);

    try {
      final summary = await _repository.finish();
      final project = _project;

      if (project != null && ref.mounted) {
        final projects = ref.read(projectRepositoryProvider);
        if (summary.frameCount > 0) {
          await projects.markCaptured(project.id, summary.frameCount);
        } else {
          await projects.markFailed(project.id);
        }
        ref.invalidate(projectsProvider);
        // The live screen cached this project while it was still capturing;
        // drop it so the details screen shows the finished row.
        ref.invalidate(projectByIdProvider(project.id));
      }

      if (ref.mounted) {
        state = state.copyWith(phase: ScanPhase.finished, summary: summary);
      }
      return summary;
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(
          phase: ScanPhase.error,
          errorMessage: _message(error),
        );
      }
      return null;
    }
  }

  Future<void> discard() async {
    if (state.phase == ScanPhase.finished) return;
    state = state.copyWith(phase: ScanPhase.finishing);

    try {
      await _repository.stop();
    } catch (_) {
      // Deleting the project below is the user's intent; a writer that already
      // stopped must not block that.
    }

    final project = _project;
    if (project != null && ref.mounted) {
      await ref.read(projectRepositoryProvider).delete(project.id);
      ref.invalidate(projectsProvider);
    }
  }

  void _handleEvent(ScannerEvent event) {
    if (!ref.mounted) return;

    switch (event) {
      case final TrackingEvent tracking:
        final reason = tracking.reason;
        state = state.copyWith(
          trackingState: tracking.state,
          trackingReason: reason,
          clearTrackingReason: reason == null || reason == 'NONE',
          depthAvailable: tracking.depthAvailable,
        );
      case final CaptureEvent capture:
        state = state.copyWith(progress: capture.progress);
      case final ScannerErrorEvent error:
        state = state.copyWith(errorMessage: error.message);
      case SessionEvent():
      case UnknownScannerEvent():
        break;
    }
  }

  String _message(Object error) {
    if (error is ScannerException) return error.message;
    return error.toString();
  }
}
