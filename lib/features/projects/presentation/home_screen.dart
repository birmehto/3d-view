import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../application/projects_controller.dart';
import '../data/project_repository.dart';
import 'widgets/project_card.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  Future<void> _createSample(BuildContext context, WidgetRef ref) async {
    try {
      final project = await ref.read(projectRepositoryProvider).createSample();
      ref.invalidate(projectsProvider);
      if (context.mounted) {
        context.push('/projects/${project.id}');
      }
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final projects = ref.watch(projectsProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Icon(Icons.view_in_ar_outlined, color: scheme.primary),
            const SizedBox(width: 10),
            const Text('ScanForge'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'How to use',
            onPressed: () => context.push('/how-to-use'),
            icon: const Icon(Icons.help_outline),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: () => ref.read(projectsProvider.notifier).refresh(),
            icon: const Icon(Icons.refresh),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (value) {
              if (value == 'sample') _createSample(context, ref);
              if (value == 'guide') context.push('/how-to-use');
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'guide',
                child: Text('How to use'),
              ),
              PopupMenuItem(
                value: 'sample',
                child: Text('Try sample 3D scan'),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.push('/scan/setup'),
        icon: const Icon(Icons.add_a_photo_outlined),
        label: const Text('New scan'),
      ),
      body: projects.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => _ErrorState(
          message: error.toString(),
          onRetry: () => ref.read(projectsProvider.notifier).refresh(),
        ),
        data: (items) => RefreshIndicator(
          onRefresh: () => ref.read(projectsProvider.notifier).refresh(),
          child: items.isEmpty
              ? _EmptyState(onTrySample: () => _createSample(context, ref))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 104),
                      itemCount: items.length + 1,
                      itemBuilder: (context, index) {
                        if (index == 0) return const _ListHeader();
                        final project = items[index - 1];
                        return ProjectCard(
                          project: project,
                          onTap: () => context.push('/projects/${project.id}'),
                          onOpen3D: project.frameCount > 0
                              ? () => context.push(
                                  '/projects/${project.id}/view3d',
                                )
                              : null,
                        );
                      },
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

class _ListHeader extends StatelessWidget {
  const _ListHeader();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        'YOUR SCANS',
        style: theme.textTheme.labelMedium?.copyWith(
          letterSpacing: 1.4,
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onTrySample});

  final VoidCallback onTrySample;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer.withValues(alpha: 0.35),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.view_in_ar_outlined,
                      size: 48,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Scan your first object',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Capture RGB, depth and camera poses entirely on this '
                    'device. Nothing is uploaded.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 28),
                  FilledButton.icon(
                    onPressed: () => context.push('/scan/setup'),
                    icon: const Icon(Icons.add_a_photo_outlined),
                    label: const Text('Start a scan'),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: onTrySample,
                    icon: const Icon(Icons.view_in_ar_outlined),
                    label: const Text('Try sample 3D scan'),
                  ),
                  const SizedBox(height: 10),
                  TextButton.icon(
                    onPressed: () => context.push('/how-to-use'),
                    icon: const Icon(Icons.help_outline),
                    label: const Text('How to use'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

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
            Text(
              'Could not load projects',
              style: Theme.of(context).textTheme.titleMedium,
            ),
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
