import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/storage/project_paths.dart';
import '../../../core/utils/formatters.dart';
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

    return Scaffold(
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
          return _DetailsBody(
            project: value,
            deleting: _deleting,
            onDelete: () => _delete(value),
          );
        },
      ),
    );
  }
}

class _DetailsBody extends StatelessWidget {
  const _DetailsBody({
    required this.project,
    required this.deleting,
    required this.onDelete,
  });

  final ScanProject project;
  final bool deleting;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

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
        if (project.status == ProjectStatus.interrupted) ...[
          const SizedBox(height: 16),
          _NoticeCard(
            icon: Icons.warning_amber_outlined,
            color: scheme.error,
            title: 'Capture was interrupted',
            message:
                'The app closed before this scan was finished. Frames already '
                'written are kept on disk, but the project is not marked complete.',
          ),
        ],
        if (project.status == ProjectStatus.failed) ...[
          const SizedBox(height: 16),
          _NoticeCard(
            icon: Icons.error_outline,
            color: scheme.error,
            title: 'No frames were captured',
            message:
                'The session ended before any depth frames were saved. Delete '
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
            _InfoRow(label: 'Images', value: 'images/'),
            _InfoRow(label: 'Depth', value: 'depth/'),
            _InfoRow(label: 'Frame index', value: 'frames.jsonl'),
            _InfoRow(label: 'Metadata', value: 'metadata.json'),
          ],
        ),
        const SizedBox(height: 22),
        _NoticeCard(
          icon: Icons.construction_outlined,
          color: scheme.tertiary,
          title: 'Capture milestone',
          message: project.captureMode.hasDepth
              ? 'This build captures RGB, depth, poses and intrinsics. Point '
                    'cloud, TSDF fusion, mesh extraction, texturing and GLB '
                    'export arrive in later milestones. No reconstruction is '
                    'faked here.'
              : 'This build captures RGB frames with ${project.captureMode.label}. '
                    'Depth is not available on this device, so reconstruction '
                    'will use photogrammetry in a later milestone. No '
                    'reconstruction is faked here.',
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
