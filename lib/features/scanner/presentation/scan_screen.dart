import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/platform/scanner_models.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/status_pill.dart';
import '../../projects/application/projects_controller.dart';
import '../../projects/domain/scan_project.dart';
import '../application/scan_controller.dart';
import '../domain/scan_state.dart';
import 'widgets/ar_preview.dart';

class ScanScreen extends ConsumerWidget {
  const ScanScreen({super.key, required this.projectId});

  final String projectId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final project = ref.watch(projectByIdProvider(projectId));

    return project.when(
      skipLoadingOnReload: true,
      skipLoadingOnRefresh: true,
      loading: () => const _FullScreenMessage(
        icon: Icons.hourglass_empty,
        title: 'Loading project…',
        child: CircularProgressIndicator(),
      ),
      error: (error, _) => _FullScreenMessage(
        icon: Icons.error_outline,
        title: 'Could not load project',
        message: error.toString(),
      ),
      data: (value) {
        if (value == null) {
          return const _FullScreenMessage(
            icon: Icons.search_off,
            title: 'Project not found',
          );
        }
        return _ScanSessionView(key: ValueKey(value.id), project: value);
      },
    );
  }
}

class _ScanSessionView extends ConsumerStatefulWidget {
  const _ScanSessionView({super.key, required this.project});

  final ScanProject project;

  @override
  ConsumerState<_ScanSessionView> createState() => _ScanSessionViewState();
}

class _ScanSessionViewState extends ConsumerState<_ScanSessionView> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(scanControllerProvider.notifier).initialize(widget.project);
    });
  }

  Future<void> _finish() async {
    final summary = await ref.read(scanControllerProvider.notifier).finish();
    if (!mounted) return;
    if (summary == null) {
      final message =
          ref.read(scanControllerProvider).errorMessage ??
          'The scan could not be finished.';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
      return;
    }
    context.go('/projects/${widget.project.id}');
  }

  Future<void> _discardAndGoHome() async {
    await ref.read(scanControllerProvider.notifier).discard();
    if (mounted) context.go('/');
  }

  Future<void> _togglePause() async {
    await ref.read(scanControllerProvider.notifier).togglePause();
  }

  Future<void> _confirmExit() async {
    final state = ref.read(scanControllerProvider);
    if (state.phase == ScanPhase.finishing) return;
    if (state.phase == ScanPhase.finished) {
      context.go('/projects/${widget.project.id}');
      return;
    }

    if (state.phase == ScanPhase.idle || state.phase == ScanPhase.error) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Discard scan?'),
          content: const Text(
            'This scan has not been saved. Its captured frames will be deleted.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Keep'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Discard'),
            ),
          ],
        ),
      );
      if (discard == true) await _discardAndGoHome();
      return;
    }

    final action = await showDialog<_ExitAction>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Finish scanning?'),
        content: const Text(
          'Finish and save this capture, discard it, or keep scanning.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(_ExitAction.keep),
            child: const Text('Keep scanning'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(_ExitAction.discard),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Discard'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_ExitAction.finish),
            child: const Text('Finish & save'),
          ),
        ],
      ),
    );

    switch (action) {
      case _ExitAction.finish:
        await _finish();
      case _ExitAction.discard:
        await _discardAndGoHome();
      case _ExitAction.keep:
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(scanControllerProvider);
    final activeMode = state.captureMode == CaptureMode.none
        ? widget.project.captureMode
        : state.captureMode;
    final size = MediaQuery.sizeOf(context);
    final isLandscapeWide = size.width > size.height && size.width > 640;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _confirmExit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            Positioned.fill(
              child: activeMode == CaptureMode.rgbCamera
                  ? const CameraPreview()
                  : const ArPreview(),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0, 0.18, 0.55, 1],
                      colors: [
                        Colors.black.withValues(alpha: 0.6),
                        Colors.transparent,
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.92),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: isLandscapeWide
                    ? Row(
                        children: [
                          Expanded(
                            child: Align(
                              alignment: Alignment.topLeft,
                              child: _TopBar(
                                projectName: widget.project.name,
                                state: state,
                                onBack: _confirmExit,
                              ),
                            ),
                          ),
                          const SizedBox(width: 16),
                          SizedBox(
                            width: 340,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                if (state.errorMessage != null) ...[
                                  _ErrorBanner(message: state.errorMessage!),
                                  const SizedBox(height: 10),
                                ],
                                _BottomPanel(
                                  state: state,
                                  onTogglePause: _togglePause,
                                  onFinish: _finish,
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    : Column(
                        children: [
                          _TopBar(
                            projectName: widget.project.name,
                            state: state,
                            onBack: _confirmExit,
                          ),
                          const Spacer(),
                          if (state.errorMessage != null) ...[
                            _ErrorBanner(message: state.errorMessage!),
                            const SizedBox(height: 10),
                          ],
                          _BottomPanel(
                            state: state,
                            onTogglePause: _togglePause,
                            onFinish: _finish,
                          ),
                        ],
                      ),
              ),
            ),
            if (state.isBusy) _BusyOverlay(phase: state.phase),
            if (state.phase == ScanPhase.error)
              _FailureOverlay(
                message:
                    state.errorMessage ?? 'The AR session could not start.',
                canFallbackToCamera: activeMode.usesArCore,
                onFallbackToCamera: () => ref
                    .read(scanControllerProvider.notifier)
                    .fallbackToStandardCamera(),
                onDiscard: _discardAndGoHome,
              ),
          ],
        ),
      ),
    );
  }
}

enum _ExitAction { keep, discard, finish }

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.projectName,
    required this.state,
    required this.onBack,
  });

  final String projectName;
  final ScanState state;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        _RoundButton(icon: Icons.arrow_back, onPressed: onBack),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                projectName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                state.captureMode.label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: Colors.white70,
                ),
              ),
            ],
          ),
        ),
        if (state.phase == ScanPhase.scanning)
          const StatusPill(
            label: 'REC',
            color: Color(0xFFFF6B6B),
            icon: Icons.fiber_manual_record,
          ),
      ],
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.onPressed});

  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.4),
      shape: const CircleBorder(),
      child: IconButton(
        onPressed: onPressed,
        icon: Icon(icon, color: Colors.white),
      ),
    );
  }
}

class _BottomPanel extends StatelessWidget {
  const _BottomPanel({
    required this.state,
    required this.onTogglePause,
    required this.onFinish,
  });

  final ScanState state;
  final VoidCallback onTogglePause;
  final VoidCallback onFinish;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final trackingColor = state.isTracking ? scheme.primary : scheme.tertiary;
    final depthColor = state.depthAvailable || !state.captureMode.hasDepth
        ? scheme.primary
        : scheme.tertiary;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              StatusPill(
                label: state.trackingLabel,
                color: trackingColor,
                icon: state.isTracking ? Icons.gps_fixed : Icons.gps_not_fixed,
              ),
              StatusPill(
                label: state.captureMode.hasDepth
                    ? (state.depthAvailable
                          ? 'Depth stream'
                          : 'Waiting for depth')
                    : 'RGB capture',
                color: depthColor,
                icon: state.captureMode.hasDepth
                    ? Icons.landscape_outlined
                    : Icons.photo_camera_outlined,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            state.guidance,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: _Stat(
                  label: 'FRAMES',
                  value: '${state.progress.frameCount}',
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: _Stat(
                  label: 'TIME',
                  value: formatDuration(state.progress.elapsed),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: _Stat(
                  label: 'CAPTURED',
                  value: formatBytes(state.progress.bytesWritten),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: state.canPause ? onTogglePause : null,
                  icon: Icon(
                    state.phase == ScanPhase.paused
                        ? Icons.play_arrow
                        : Icons.pause,
                  ),
                  label: Text(
                    state.phase == ScanPhase.paused ? 'Resume' : 'Pause',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: state.canFinish ? onFinish : null,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('Finish'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            letterSpacing: 1.1,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_outlined, color: scheme.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _BusyOverlay extends StatelessWidget {
  const _BusyOverlay({required this.phase});

  final ScanPhase phase;

  @override
  Widget build(BuildContext context) {
    final label = phase == ScanPhase.initializing
        ? 'Starting AR session…'
        : 'Saving captured frames…';

    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.65),
        child: Center(
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(label),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FailureOverlay extends StatelessWidget {
  const _FailureOverlay({
    required this.message,
    required this.canFallbackToCamera,
    required this.onFallbackToCamera,
    required this.onDiscard,
  });

  final String message;
  final bool canFallbackToCamera;
  final VoidCallback onFallbackToCamera;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.78),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline, size: 42, color: scheme.error),
                    const SizedBox(height: 14),
                    Text(
                      'Scanning could not start',
                      style: Theme.of(context).textTheme.titleLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 20),
                    if (canFallbackToCamera) ...[
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: onFallbackToCamera,
                          icon: const Icon(Icons.photo_camera_outlined),
                          label: const Text('Use standard camera'),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: onDiscard,
                        child: const Text('Back to setup'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FullScreenMessage extends StatelessWidget {
  const _FullScreenMessage({
    required this.icon,
    required this.title,
    this.message,
    this.child,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 40, color: scheme.onSurfaceVariant),
              const SizedBox(height: 16),
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              if (message != null) ...[
                const SizedBox(height: 8),
                Text(
                  message!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ],
              if (child != null) ...[const SizedBox(height: 20), child!],
            ],
          ),
        ),
      ),
    );
  }
}
