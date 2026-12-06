import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/storage/project_paths.dart';
import '../../../core/utils/formatters.dart';
import '../../viewer3d/data/reconstruction_engine.dart';
import '../../viewer3d/domain/mesh_3d.dart';
import '../../viewer3d/presentation/widgets/model_3d_viewport.dart';
import '../application/projects_controller.dart';
import '../data/project_repository.dart';
import '../domain/scan_project.dart';
import 'widgets/project_card.dart';

class ProjectDetailsScreen extends ConsumerStatefulWidget {
  const ProjectDetailsScreen({super.key, required this.projectId});

  final String projectId;

  @override
  ConsumerState<ProjectDetailsScreen> createState() =>
      _ProjectDetailsScreenState();
}

class _ProjectDetailsScreenState extends ConsumerState<ProjectDetailsScreen> {
  bool _deleting = false;
  bool _exporting = false;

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
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Saved ${format.toUpperCase()} to $path')),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Export failed: $error')));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _delete(ScanProject project) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "${project.name}"?'),
        content: const Text(
          'All captured RGB frames, depth maps and poses will be removed from '
          'this device. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    setState(() => _deleting = true);
    try {
      await ref.read(projectRepositoryProvider).delete(project.id);
      ref.invalidate(projectsProvider);
      if (mounted) context.go('/');
    } catch (error) {
      if (!mounted) return;
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    final project = ref.watch(projectByIdProvider(widget.projectId));

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) context.go('/');
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Home',
            onPressed: () => context.go('/'),
            icon: const Icon(Icons.home_outlined),
          ),
          title: const Text('Project'),
        ),
        body: project.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text('Could not load project:\n$error'),
            ),
          ),
          data: (value) {
            if (value == null) {
              return const Center(child: Text('Project not found.'));
            }
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: _DetailsBody(
                  project: value,
                  deleting: _deleting,
                  exporting: _exporting,
                  onOpen3D: () => context.push('/projects/${value.id}/view3d'),
                  onExport: (model, format) => _export(value, model, format),
                  onDelete: () => _delete(value),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _DetailsBody extends ConsumerWidget {
  const _DetailsBody({
    required this.project,
    required this.deleting,
    required this.exporting,
    required this.onOpen3D,
    required this.onExport,
    required this.onDelete,
  });

  final ScanProject project;
  final bool deleting;
  final bool exporting;
  final VoidCallback onOpen3D;
  final void Function(Model3D model, String format) onExport;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final canBuild3D = project.frameCount > 0;
    final modelAsync = canBuild3D
        ? ref.watch(projectModel3DProvider(project.id))
        : null;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(22),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(
                      Icons.view_in_ar_outlined,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      project.name,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              ProjectStatusPill(status: project.status),
              const SizedBox(height: 14),
              Text(
                'Created ${formatDateTime(project.createdAt)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (canBuild3D && modelAsync != null) ...[
          const SizedBox(height: 20),
          _Model3DPreviewCard(
            project: project,
            modelAsync: modelAsync,
            exporting: exporting,
            onOpenFullScreen: onOpen3D,
            onExport: onExport,
            onRetry: () => ref.invalidate(projectModel3DProvider(project.id)),
          ),
          const SizedBox(height: 18),
          _CapturedFramesStrip(storagePath: project.storagePath),
        ],
        if (project.status == ProjectStatus.interrupted) ...[
          const SizedBox(height: 16),
          _NoticeCard(
            icon: Icons.warning_amber_outlined,
            color: scheme.error,
            title: 'Capture was interrupted',
            message:
                'The app closed before this scan was finished. Frames already '
                'written are kept on disk and can still be previewed in 3D.',
          ),
        ],
        if (project.status == ProjectStatus.failed) ...[
          const SizedBox(height: 16),
          _NoticeCard(
            icon: Icons.error_outline,
            color: scheme.error,
            title: 'No frames were captured',
            message:
                'The session ended before any frames were saved. Delete '
                'this project and try again in a well-lit, textured environment.',
          ),
        ],
        const SizedBox(height: 22),
        Text(
          'CAPTURE',
          style: theme.textTheme.labelMedium?.copyWith(
            letterSpacing: 1.4,
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        _InfoCard(
          rows: [
            _InfoRow(label: 'Mode', value: project.captureMode.label),
            _InfoRow(label: 'Frames', value: '${project.frameCount}'),
            _InfoRow(
              label: 'Storage',
              valueWidget: _StorageSize(storagePath: project.storagePath),
            ),
            _InfoRow(
              label: 'Updated',
              value: formatDateTime(project.updatedAt),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _InfoCard(
          rows: [
            const _InfoRow(label: 'Images', value: 'images/'),
            if (project.captureMode.hasDepth)
              const _InfoRow(label: 'Depth', value: 'depth/'),
            const _InfoRow(label: 'Frame index', value: 'frames.jsonl'),
            const _InfoRow(label: '3D cache', value: 'model_3d.bin'),
          ],
        ),
        const SizedBox(height: 24),
        OutlinedButton.icon(
          onPressed: deleting ? null : onDelete,
          icon: deleting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.delete_outline),
          label: Text(deleting ? 'Deleting…' : 'Delete project'),
          style: OutlinedButton.styleFrom(
            foregroundColor: scheme.error,
            side: BorderSide(color: scheme.error.withValues(alpha: 0.5)),
          ),
        ),
      ],
    );
  }
}

class _Model3DPreviewCard extends StatelessWidget {
  const _Model3DPreviewCard({
    required this.project,
    required this.modelAsync,
    required this.exporting,
    required this.onOpenFullScreen,
    required this.onExport,
    required this.onRetry,
  });

  final ScanProject project;
  final AsyncValue<Model3D> modelAsync;
  final bool exporting;
  final VoidCallback onOpenFullScreen;
  final void Function(Model3D model, String format) onExport;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.view_in_ar, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Text(
                '3D VIEW',
                style: theme.textTheme.labelMedium?.copyWith(
                  letterSpacing: 1.4,
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                'Drag to orbit · Pinch to zoom',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 280,
            child: modelAsync.when(
              loading: () => const DecoratedBox(
                decoration: BoxDecoration(
                  color: Color(0xFF0A1018),
                  borderRadius: BorderRadius.all(Radius.circular(18)),
                ),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 12),
                      Text('Building 3D model from captured frames…'),
                    ],
                  ),
                ),
              ),
              error: (err, _) => DecoratedBox(
                decoration: const BoxDecoration(
                  color: Color(0xFF0A1018),
                  borderRadius: BorderRadius.all(Radius.circular(18)),
                ),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('3D build error: $err'),
                      const SizedBox(height: 8),
                      OutlinedButton(
                        onPressed: onRetry,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),
              data: (model) => Stack(
                children: [
                  Model3DViewport(model: model, compact: true),
                  Positioned(
                    right: 10,
                    bottom: 10,
                    child: FilledButton.tonalIcon(
                      onPressed: onOpenFullScreen,
                      icon: const Icon(Icons.open_in_full, size: 16),
                      label: const Text('Full 3D'),
                    ),
                  ),
                  Positioned(
                    left: 10,
                    top: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.58),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${model.method.label} · ${model.vertexCount} pts',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (modelAsync.asData?.value != null &&
              !modelAsync.asData!.value.isEmpty) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: onOpenFullScreen,
                icon: const Icon(Icons.view_in_ar_outlined),
                label: const Text('Open Full 3D Viewer'),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: exporting
                        ? null
                        : () => onExport(modelAsync.asData!.value, 'ply'),
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: const Text('Export .PLY'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: exporting
                        ? null
                        : () => onExport(modelAsync.asData!.value, 'obj'),
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: const Text('Export .OBJ'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CapturedFramesStrip extends ConsumerWidget {
  const _CapturedFramesStrip({required this.storagePath});

  final String storagePath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return FutureBuilder<List<CapturedFrameThumb>>(
      future: ref
          .read(reconstructionEngineProvider)
          .listCapturedFrameThumbs(storagePath, limit: 12),
      builder: (context, snapshot) {
        final thumbs = snapshot.data ?? const [];
        if (thumbs.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'CAPTURED FRAMES',
              style: theme.textTheme.labelMedium?.copyWith(
                letterSpacing: 1.4,
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 84,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: thumbs.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final thumb = thumbs[index];
                  return ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: RotatedBox(
                      quarterTurns: (thumb.rotationDegrees ~/ 90) % 4,
                      child: Image.file(
                        thumb.file,
                        width: 84,
                        height: 84,
                        fit: BoxFit.cover,
                        cacheWidth: 168,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.rows});

  final List<_InfoRow> rows;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          for (var index = 0; index < rows.length; index++) ...[
            if (index > 0)
              Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      rows[index].label,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  if (rows[index].valueWidget != null)
                    rows[index].valueWidget!
                  else
                    Text(
                      rows[index].value ?? '',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _InfoRow {
  const _InfoRow({required this.label, this.value, this.valueWidget});

  final String label;
  final String? value;
  final Widget? valueWidget;
}

class _StorageSize extends StatelessWidget {
  const _StorageSize({required this.storagePath});

  final String storagePath;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<int>(
      future: ProjectPaths.forStoragePath(storagePath).sizeBytes(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const Text('…');
        return Text(
          formatBytes(snapshot.data!),
          style: const TextStyle(fontWeight: FontWeight.w600),
        );
      },
    );
  }
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  message,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
