import 'package:material_ui/material_ui.dart';

import '../../../../core/utils/formatters.dart';
import '../../../../core/widgets/status_pill.dart';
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

/// One row in the project card: name, frame count, date.
class ProjectCard extends StatelessWidget {
  const ProjectCard({super.key, required this.project, required this.onTap});

  final ScanProject project;
  final VoidCallback onTap;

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
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  project.status.hasUsableCapture
                      ? Icons.view_in_ar_outlined
                      : Icons.broken_image_outlined,
                  color: scheme.primary,
                ),
              ),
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
              Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
