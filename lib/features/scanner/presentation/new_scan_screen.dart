import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/platform/scanner_bridge.dart';
import '../../../core/platform/scanner_models.dart';
import '../../projects/application/projects_controller.dart';
import '../../projects/data/project_repository.dart';
import '../application/capabilities_controller.dart';

class NewScanScreen extends ConsumerStatefulWidget {
  const NewScanScreen({super.key});

  @override
  ConsumerState<NewScanScreen> createState() => _NewScanScreenState();
}

class _NewScanScreenState extends ConsumerState<NewScanScreen>
    with WidgetsBindingObserver {
  late final TextEditingController _nameController;
  CaptureMode? _selectedMode;
  bool _creating = false;
  bool _requestingPermission = false;
  bool _installingArCore = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final now = DateTime.now();
    _nameController = TextEditingController(
      text:
          'Scan ${_two(now.day)}/${_two(now.month)} '
          '${_two(now.hour)}:${_two(now.minute)}',
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _nameController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning from the Play Store (ARCore install) or system settings should
    // re-run the checks instead of leaving stale results on screen.
    if (state == AppLifecycleState.resumed) {
      ref.invalidate(scannerCapabilitiesProvider);
    }
  }

  Future<void> _grantPermission() async {
    setState(() => _requestingPermission = true);
    try {
      final granted = await ref
          .read(scannerBridgeProvider)
          .requestCameraPermission();
      if (!mounted) return;
      if (granted) {
        ref.invalidate(scannerCapabilitiesProvider);
      } else {
        _showMessage('Camera permission was not granted.');
      }
    } catch (error) {
      if (mounted) _showMessage(error.toString());
    } finally {
      if (mounted) setState(() => _requestingPermission = false);
    }
  }

  Future<void> _installArCore() async {
    setState(() => _installingArCore = true);
    try {
      final status = await ref
          .read(scannerBridgeProvider)
          .requestArCoreInstall();
      if (!mounted) return;
      ref.invalidate(scannerCapabilitiesProvider);
      if (status == 'DECLINED') {
        _showMessage('ARCore installation was declined.');
      } else {
        _showMessage(
          'Complete the ARCore installation, then return to this screen.',
        );
      }
    } catch (error) {
      if (mounted) _showMessage(error.toString());
    } finally {
      if (mounted) setState(() => _installingArCore = false);
    }
  }

  Future<void> _startScan(
    ScannerCapabilities capabilities,
    CaptureMode mode,
  ) async {
    if (!capabilities.canScan || _creating) return;
    setState(() => _creating = true);
    try {
      final project = await ref
          .read(projectRepositoryProvider)
          .create(_nameController.text, mode);
      ref.invalidate(projectsProvider);
      if (!mounted) return;
      context.go('/scan/live/${project.id}');
    } catch (error) {
      if (mounted) _showMessage(error.toString());
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final capabilities = ref.watch(scannerCapabilitiesProvider);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (context.canPop()) {
          context.pop();
        } else {
          context.go('/');
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Back to Home',
            onPressed: () {
              if (context.canPop()) {
                context.pop();
              } else {
                context.go('/');
              }
            },
            icon: const Icon(Icons.arrow_back),
          ),
          title: const Text('New scan'),
          actions: [
            IconButton(
              tooltip: 'How to use',
              onPressed: () => context.push('/how-to-use'),
              icon: const Icon(Icons.help_outline),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: capabilities.when(
          loading: () => const _CheckingState(),
          error: (error, _) => _CheckError(
            message: error.toString(),
            onRetry: () => ref.invalidate(scannerCapabilitiesProvider),
          ),
          data: (caps) {
            final activeMode =
                (_selectedMode != null &&
                    caps.availableModes.contains(_selectedMode))
                ? _selectedMode!
                : caps.captureMode;
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: _SetupBody(
                  capabilities: caps,
                  selectedMode: activeMode,
                  onModeChanged: (mode) => setState(() => _selectedMode = mode),
                  nameController: _nameController,
                  creating: _creating,
                  requestingPermission: _requestingPermission,
                  installingArCore: _installingArCore,
                  onGrantPermission: _grantPermission,
                  onInstallArCore: _installArCore,
                  onCheckAgain: () => ref.invalidate(scannerCapabilitiesProvider),
                  onStart: () => _startScan(caps, activeMode),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _SetupBody extends StatelessWidget {
  const _SetupBody({
    required this.capabilities,
    required this.selectedMode,
    required this.onModeChanged,
    required this.nameController,
    required this.creating,
    required this.requestingPermission,
    required this.installingArCore,
    required this.onGrantPermission,
    required this.onInstallArCore,
    required this.onCheckAgain,
    required this.onStart,
  });

  final ScannerCapabilities capabilities;
  final CaptureMode selectedMode;
  final ValueChanged<CaptureMode> onModeChanged;
  final TextEditingController nameController;
  final bool creating;
  final bool requestingPermission;
  final bool installingArCore;
  final VoidCallback onGrantPermission;
  final VoidCallback onInstallArCore;
  final VoidCallback onCheckAgain;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final blockingReason = capabilities.blockingReason;
    final depth = capabilities.depthSupported;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            children: [
              Icon(Icons.phone_android, color: scheme.primary),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      capabilities.deviceModel,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      capabilities.androidSdk > 0
                          ? 'Android API ${capabilities.androidSdk}'
                                '${capabilities.arcoreVersion != null ? ' · ARCore ${capabilities.arcoreVersion}' : ''}'
                          : 'Device check complete',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _CaptureModeCard(
          mode: selectedMode,
          availableModes: capabilities.availableModes,
          onModeChanged: onModeChanged,
        ),
        const SizedBox(height: 24),
        Text(
          'DEVICE CHECK',
          style: theme.textTheme.labelMedium?.copyWith(
            letterSpacing: 1.4,
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        _CapabilityTile(
          icon: Icons.view_in_ar_outlined,
          title: 'ARCore',
          detail: switch (capabilities.arcoreStatus) {
            ArCoreStatus.installed => 'Installed and ready',
            ArCoreStatus.notInstalled => 'Not installed',
            ArCoreStatus.outdated => 'Update required',
            ArCoreStatus.unsupported => 'Not supported by this device',
            ArCoreStatus.unknown => 'Availability unknown',
          },
          state: switch (capabilities.arcoreStatus) {
            ArCoreStatus.installed => _CheckState.ok,
            ArCoreStatus.notInstalled => _CheckState.warning,
            ArCoreStatus.outdated => _CheckState.warning,
            ArCoreStatus.unsupported => _CheckState.blocked,
            ArCoreStatus.unknown => _CheckState.blocked,
          },
        ),
        _CapabilityTile(
          icon: Icons.landscape_outlined,
          title: 'Depth API',
          detail: depth == true
              ? 'Supported (DepthMode.AUTOMATIC)'
              : depth == false
              ? 'Not supported — RGB capture will be used'
              : capabilities.depthProbeError ??
                    'Grant camera permission to verify',
          state: depth == true
              ? _CheckState.ok
              : depth == false
              ? _CheckState.warning
              : _CheckState.warning,
        ),
        _CapabilityTile(
          icon: Icons.photo_camera_outlined,
          title: 'Camera',
          detail: capabilities.cameraPresent
              ? 'Camera hardware detected'
              : 'No camera detected',
          state: capabilities.cameraPresent
              ? _CheckState.ok
              : _CheckState.blocked,
        ),
        _CapabilityTile(
          icon: Icons.lock_outline,
          title: 'Camera permission',
          detail: capabilities.cameraPermissionGranted
              ? 'Granted'
              : 'Not granted yet',
          state: capabilities.cameraPermissionGranted
              ? _CheckState.ok
              : _CheckState.warning,
        ),
        _CapabilityTile(
          icon: Icons.memory_outlined,
          title: 'Memory',
          detail:
              '${capabilities.totalMemoryMb} MB total · '
              '${capabilities.availableMemoryMb} MB free · '
              '${capabilities.requiredMemoryMb} MB required'
              '${capabilities.lowRamDevice ? ' · low-RAM device' : ''}',
          state: capabilities.memorySufficient
              ? _CheckState.ok
              : _CheckState.blocked,
        ),
        if (blockingReason != null) ...[
          const SizedBox(height: 16),
          _BlockingCard(message: blockingReason),
        ] else ...[
          const SizedBox(height: 16),
          _ReadyCard(capabilities: capabilities),
        ],
        const SizedBox(height: 24),
        TextField(
          controller: nameController,
          maxLength: 40,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: 'Project name',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
        const SizedBox(height: 8),
        if (capabilities.needsCameraPermission)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: FilledButton.tonalIcon(
              onPressed: requestingPermission ? null : onGrantPermission,
              icon: const Icon(Icons.lock_open),
              label: Text(
                requestingPermission
                    ? 'Requesting permission…'
                    : 'Grant camera permission',
              ),
            ),
          ),
        if (capabilities.arcoreStatus == ArCoreStatus.notInstalled ||
            capabilities.arcoreStatus == ArCoreStatus.outdated)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: FilledButton.tonalIcon(
              onPressed: installingArCore ? null : onInstallArCore,
              icon: const Icon(Icons.download_outlined),
              label: Text(
                installingArCore
                    ? 'Opening Play Store…'
                    : 'Install / update ARCore',
              ),
            ),
          ),
        OutlinedButton.icon(
          onPressed: onCheckAgain,
          icon: const Icon(Icons.refresh),
          label: const Text('Check again'),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: capabilities.canScan && !creating ? onStart : null,
          icon: creating
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.play_arrow),
          label: Text(creating ? 'Preparing…' : 'Start scanning'),
        ),
        const SizedBox(height: 18),
        Text(
          'Captured RGB frames, depth maps, poses and intrinsics are written '
          'to this device only. Reconstruction runs locally.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
            height: 1.4,
          ),
        ),
      ],
    );
  }
}

enum _CheckState { ok, warning, blocked }

class _CapabilityTile extends StatelessWidget {
  const _CapabilityTile({
    required this.icon,
    required this.title,
    required this.detail,
    required this.state,
  });

  final IconData icon;
  final String title;
  final String detail;
  final _CheckState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = switch (state) {
      _CheckState.ok => scheme.primary,
      _CheckState.warning => scheme.tertiary,
      _CheckState.blocked => scheme.error,
    };
    final stateIcon = switch (state) {
      _CheckState.ok => Icons.check_circle,
      _CheckState.warning => Icons.info_outline,
      _CheckState.blocked => Icons.cancel_outlined,
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 22, color: scheme.onSurfaceVariant),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Icon(stateIcon, size: 20, color: color),
        ],
      ),
    );
  }
}

class _BlockingCard extends StatelessWidget {
  const _BlockingCard({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.error.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_outlined, color: scheme.error),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

class _CaptureModeCard extends StatelessWidget {
  const _CaptureModeCard({
    required this.mode,
    required this.availableModes,
    required this.onModeChanged,
  });

  final CaptureMode mode;
  final List<CaptureMode> availableModes;
  final ValueChanged<CaptureMode> onModeChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = mode.hasDepth ? scheme.primary : scheme.tertiary;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withValues(alpha: 0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                mode.hasDepth
                    ? Icons.view_in_ar_outlined
                    : Icons.photo_camera_outlined,
                color: color,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Capture mode · ${mode.label}',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      mode.description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (availableModes.length > 1) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final option in availableModes)
                  ChoiceChip(
                    label: Text(option.label),
                    selected: option == mode,
                    onSelected: (_) => onModeChanged(option),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _ReadyCard extends StatelessWidget {
  const _ReadyCard({required this.capabilities});

  final ScannerCapabilities capabilities;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final warning = capabilities.captureWarning;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.25),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            warning == null ? Icons.check_circle_outline : Icons.info_outline,
            color: warning == null ? scheme.primary : scheme.tertiary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              warning ??
                  'This device supports RGB + depth capture. Keep the object '
                      'matte, still and well lit for the best result.',
            ),
          ),
        ],
      ),
    );
  }
}

class _CheckingState extends StatelessWidget {
  const _CheckingState();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('Checking device compatibility…'),
        ],
      ),
    );
  }
}

class _CheckError extends StatelessWidget {
  const _CheckError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: scheme.error),
            const SizedBox(height: 16),
            const Text('Device check failed'),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }
}

String _two(int value) => value.toString().padLeft(2, '0');
