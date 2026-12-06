import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/widgets/status_pill.dart';
import '../../projects/application/projects_controller.dart';
import '../../projects/domain/scan_project.dart';
import '../data/reconstruction_engine.dart';
import '../domain/mesh_3d.dart';
import 'widgets/model_3d_viewport.dart';

class Model3DScreen extends ConsumerStatefulWidget {
  const Model3DScreen({super.key, required this.projectId});

  final String projectId;

  @override
  ConsumerState<Model3DScreen> createState() => _Model3DScreenState();
}

class _Model3DScreenState extends ConsumerState<Model3DScreen> {
  final Model3DController _controller = Model3DController();
  Model3D? _rebuiltModel;
  bool _rebuilding = false;
  bool _exporting = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _rebuild(ScanProject project) async {
    if (_rebuilding) return;
    setState(() => _rebuilding = true);
    try {
      final model = await ref
          .read(reconstructionEngineProvider)
          .loadOrReconstruct(project, forceRebuild: true);
      if (!mounted) return;
      setState(() {
        _rebuiltModel = model;
        _rebuilding = false;
      });
      ref.invalidate(projectModel3DProvider(project.id));
    } catch (error) {
      if (!mounted) return;
      setState(() => _rebuilding = false);
      _showMessage('Rebuild failed: $error');
    }
  }

  Future<void> _export(
    ScanProject project,
    Model3D model,
    String format,
  ) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final engine = ref.read(reconstructionEngineProvider);
      final path = format == 'ply'
          ? await engine.exportPly(project, model)
          : await engine.exportObj(project, model);
      if (!mounted) return;
      _showMessage('Exported ${format.toUpperCase()} to $path');
    } catch (error) {
      if (mounted) _showMessage('Export failed: $error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final projectAsync = ref.watch(projectByIdProvider(widget.projectId));

    return projectAsync.when(
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        appBar: AppBar(title: const Text('3D View')),
        body: Center(child: Text('Could not load project: $err')),
      ),
      data: (project) {
        if (project == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('3D View')),
            body: const Center(child: Text('Project not found.')),
          );
        }

        final modelAsync = ref.watch(projectModel3DProvider(project.id));
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/projects/${project.id}');
            }
          },
          child: Scaffold(
            backgroundColor: const Color(0xFF070B10),
          body: Stack(
            children: [
              Positioned.fill(
                child: _rebuiltModel != null
                    ? Model3DViewport(
                        model: _rebuiltModel!,
                        controller: _controller,
                      )
                    : modelAsync.when(
                        loading: () => const _Building3DState(),
                        error: (err, _) => _Error3DState(
                          message: err.toString(),
                          onRetry: () =>
                              ref.invalidate(projectModel3DProvider(project.id)),
                        ),
                        data: (model) => Model3DViewport(
                          model: model,
                          controller: _controller,
                        ),
                      ),
              ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Column(
                    children: [
                      _TopOverlayBar(
                        project: project,
                        model: _rebuiltModel ?? modelAsync.asData?.value,
                        rebuilding: _rebuilding,
                        exporting: _exporting,
                        onBack: () {
                          if (context.canPop()) {
                            context.pop();
                          } else {
                            context.go('/projects/${project.id}');
                          }
                        },
                        onRebuild: () => _rebuild(project),
                        onExport: (fmt) {
                          final model =
                              _rebuiltModel ?? modelAsync.asData?.value;
                          if (model != null && !model.isEmpty) {
                            _export(project, model, fmt);
                          }
                        },
                      ),
                      const Spacer(),
                      if ((_rebuiltModel ?? modelAsync.asData?.value) != null)
                        AnimatedBuilder(
                          animation: _controller,
                          builder: (context, _) {
                            final model =
                                _rebuiltModel ?? modelAsync.asData!.value;
                            return _BottomControlDock(
                              model: model,
                              controller: _controller,
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ),
              if (_rebuilding)
                Positioned.fill(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.65),
                    child: const _Building3DState(
                      label: 'Rebuilding 3D model…',
                    ),
                  ),
                ),
            ],
          ),
          ),
        );
      },
    );
  }
}

class _TopOverlayBar extends StatelessWidget {
  const _TopOverlayBar({
    required this.project,
    required this.model,
    required this.rebuilding,
    required this.exporting,
    required this.onBack,
    required this.onRebuild,
    required this.onExport,
  });

  final ScanProject project;
  final Model3D? model;
  final bool rebuilding;
  final bool exporting;
  final VoidCallback onBack;
  final VoidCallback onRebuild;
  final ValueChanged<String> onExport;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Material(
          color: Colors.black.withValues(alpha: 0.48),
          shape: const CircleBorder(),
          child: IconButton(
            tooltip: 'Back',
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back, color: Colors.white),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                project.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (model != null) ...[
                const SizedBox(height: 3),
                StatusPill(
                  label: model!.method.label,
                  color: model!.method.isMetric
                      ? scheme.primary
                      : scheme.tertiary,
                  icon: Icons.view_in_ar_outlined,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 8),
        Material(
          color: Colors.black.withValues(alpha: 0.48),
          shape: const CircleBorder(),
          child: IconButton(
            tooltip: 'Rebuild 3D',
            onPressed: rebuilding ? null : onRebuild,
            icon: const Icon(Icons.refresh, color: Colors.white),
          ),
        ),
        const SizedBox(width: 6),
        if (model != null && !model!.isEmpty)
          Material(
            color: Colors.black.withValues(alpha: 0.48),
            shape: const CircleBorder(),
            child: PopupMenuButton<String>(
              tooltip: 'Export 3D file',
              enabled: !exporting,
              icon: const Icon(Icons.save_alt_outlined, color: Colors.white),
              onSelected: onExport,
              itemBuilder: (context) => const [
                PopupMenuItem(value: 'ply', child: Text('Export .PLY')),
                PopupMenuItem(value: 'obj', child: Text('Export .OBJ')),
              ],
            ),
          ),
      ],
    );
  }
}

class _BottomControlDock extends StatelessWidget {
  const _BottomControlDock({required this.model, required this.controller});

  final Model3D model;
  final Model3DController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final unit = model.method.isMetric ? 'm' : 'u';

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.surface.withValues(alpha: 0.90),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _StatChip(label: 'VERTICES', value: '${model.vertexCount}'),
                _StatChip(label: 'FACES', value: '${model.triangleCount}'),
                _StatChip(label: 'CAMERAS', value: '${model.cameras.length}'),
                _StatChip(
                  label: 'SIZE',
                  value:
                      '${model.extentX.toStringAsFixed(2)}×${model.extentY.toStringAsFixed(2)}$unit',
                ),
              ],
            ),
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final mode in RenderMode3D.values) ...[
                    ChoiceChip(
                      label: Text(mode.label),
                      selected: controller.renderMode == mode,
                      onSelected: (mode != RenderMode3D.points && !model.hasMesh)
                          ? null
                          : (_) => controller.setRenderMode(mode),
                    ),
                    const SizedBox(width: 6),
                  ],
                  FilterChip(
                    label: const Text('Cameras'),
                    selected: controller.showCameras,
                    onSelected: (_) => controller.toggleCameras(),
                  ),
                  const SizedBox(width: 6),
                  FilterChip(
                    label: const Text('Grid'),
                    selected: controller.showGrid,
                    onSelected: (_) => controller.toggleGrid(),
                  ),
                  const SizedBox(width: 6),
                  FilterChip(
                    label: const Text('Spin'),
                    selected: controller.autoRotate,
                    onSelected: (_) => controller.toggleAutoRotate(),
                  ),
                  const SizedBox(width: 6),
                  ActionChip(
                    avatar: const Icon(Icons.center_focus_strong, size: 16),
                    label: const Text('Reset'),
                    onPressed: controller.resetView,
                  ),
                ],
              ),
            ),
            if (controller.renderMode == RenderMode3D.points ||
                !model.hasMesh) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(
                    'Point size',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: controller.pointSize,
                      min: 1.5,
                      max: 7.0,
                      onChanged: controller.setPointSize,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  const _StatChip({required this.label, required this.value});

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
            letterSpacing: 1.0,
            color: theme.colorScheme.onSurfaceVariant,
            fontSize: 10,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _Building3DState extends StatelessWidget {
  const _Building3DState({this.label = 'Building 3D model from scan…'});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 14),
            Text(label),
          ],
        ),
      ),
    );
  }
}

class _Error3DState extends StatelessWidget {
  const _Error3DState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: scheme.error),
            const SizedBox(height: 12),
            Text(
              '3D reconstruction failed',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}
