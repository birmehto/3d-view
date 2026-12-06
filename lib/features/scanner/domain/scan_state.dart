import '../../../core/platform/scanner_models.dart';

enum ScanPhase {
  idle,
  initializing,
  scanning,
  paused,
  finishing,
  finished,
  error,
}

class ScanState {
  const ScanState({
    this.phase = ScanPhase.idle,
    this.captureMode = CaptureMode.depthAr,
    this.trackingState = 'UNKNOWN',
    this.trackingReason,
    this.depthAvailable = false,
    this.progress = const ScanProgress(),
    this.errorMessage,
    this.summary,
  });

  final ScanPhase phase;
  final CaptureMode captureMode;
  final String trackingState;
  final String? trackingReason;
  final bool depthAvailable;
  final ScanProgress progress;
  final String? errorMessage;
  final ScanSummary? summary;

  bool get isTracking => trackingState == 'TRACKING';

  bool get canPause => phase == ScanPhase.scanning || phase == ScanPhase.paused;

  bool get canFinish =>
      phase == ScanPhase.scanning || phase == ScanPhase.paused;

  bool get isBusy =>
      phase == ScanPhase.initializing || phase == ScanPhase.finishing;

  String get trackingLabel {
    if (captureMode == CaptureMode.rgbCamera) {
      return phase == ScanPhase.paused ? 'Camera paused' : 'Camera ready';
    }
    return switch (trackingState) {
      'TRACKING' => 'Tracking',
      'PAUSED' => 'Tracking paused',
      'STOPPED' => 'Tracking stopped',
      _ => 'Starting',
    };
  }

  String get guidance {
    if (phase == ScanPhase.paused) return 'Scan paused. Resume when ready.';
    if (phase == ScanPhase.finishing) return 'Saving captured frames…';
    if (!isTracking) {
      return switch (trackingReason) {
        'INSUFFICIENT_LIGHT' => 'Move to a brighter area.',
        'EXCESSIVE_MOTION' => 'Move more slowly.',
        'INSUFFICIENT_FEATURES' => 'Point at a textured object.',
        'CAMERA_UNAVAILABLE' => 'The camera is unavailable.',
        _ => 'Hold steady until tracking starts.',
      };
    }
    if (progress.frameCount == 0) {
      return 'Move slowly around the object to begin.';
    }
    if (captureMode.hasDepth &&
        progress.depthValidRatio > 0 &&
        progress.depthValidRatio < 0.15) {
      return 'Move closer and keep the object in view.';
    }
    return 'Keep the object centered and orbit slowly.';
  }

  ScanState copyWith({
    ScanPhase? phase,
    CaptureMode? captureMode,
    String? trackingState,
    String? trackingReason,
    bool? depthAvailable,
    ScanProgress? progress,
    String? errorMessage,
    ScanSummary? summary,
    bool clearError = false,
    bool clearTrackingReason = false,
  }) {
    return ScanState(
      phase: phase ?? this.phase,
      captureMode: captureMode ?? this.captureMode,
      trackingState: trackingState ?? this.trackingState,
      trackingReason: clearTrackingReason
          ? null
          : (trackingReason ?? this.trackingReason),
      depthAvailable: depthAvailable ?? this.depthAvailable,
      progress: progress ?? this.progress,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      summary: summary ?? this.summary,
    );
  }
}
