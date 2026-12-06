import 'package:material_ui/material_ui.dart';

import '../../../../core/utils/formatters.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../viewer3d/data/reconstruction_engine.dart';
import '../../domain/scan_project.dart';

class ProjectStatusPill extends StatelessWidget {
  const ProjectStatusPill({super.key, required this.status});

  final ProjectStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (status) {
      ProjectStatus.captured => scheme.primary,
      ProjectStatus.capturing => scheme.tertiary,
      ProjectStatus.interrupted => scheme.error,
      ProjectStatus.failed => scheme.error,
    };
    final icon = switch (status) {
      ProjectStatus.captured => Icons.check_circle_outline,
      ProjectStatus.capturing => Icons.radio_button_checked,
      ProjectStatus.interrupted => Icons.warning_amber_outlined,
      ProjectStatus.failed => Icons.error_outline,
    };
    return StatusPill(label: status.label, color: color, icon: icon);
  }
}

/// One row in the project card: thumbnail, name, frame count, date, 3D shortcut.
class ProjectCard extends StatelessWidget {
  const ProjectCard({
    super.key,
    required this.project,
    required this.onTap,
    this.onOpen3D,
  });

  final ScanProject project;
  final VoidCallback onTap;
  final VoidCallback? onOpen3D;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              _ProjectThumb(project: project),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      project.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${project.frameCount} frames · '
                      '${formatDateTime(project.createdAt)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ProjectStatusPill(status: project.status),
                  ],
                ),
              ),
              if (onOpen3D != null && project.frameCount > 0) ...[
                IconButton(
                  tooltip: 'Open 3D view',
                  onPressed: onOpen3D,
                  icon: Icon(Icons.view_in_ar, color: scheme.primary),
                ),
              ],
              Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProjectThumb extends StatelessWidget {
  const _ProjectThumb({required this.project});

  final ScanProject project;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<CapturedFrameThumb?>(
      future: ReconstructionEngine().findThumbnailThumb(project.storagePath),
      builder: (context, snapshot) {
        final thumb = snapshot.data;
        if (thumb != null) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: RotatedBox(
              quarterTurns: (thumb.rotationDegrees ~/ 90) % 4,
              child: Image.file(
                thumb.file,
                width: 56,
                height: 56,
                fit: BoxFit.cover,
                cacheWidth: 112,
              ),
            ),
          );
        }
        return Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Icon(
            project.status.hasUsableCapture || project.frameCount > 0
                ? Icons.view_in_ar_outlined
                : Icons.broken_image_outlined,
            color: scheme.primary,
          ),
        );
      },
    );
  }
}
