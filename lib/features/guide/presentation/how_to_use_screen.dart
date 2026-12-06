import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class HowToUseScreen extends StatelessWidget {
  const HowToUseScreen({super.key});

  void _goBack(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goBack(context);
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Back to Home',
            onPressed: () => _goBack(context),
            icon: const Icon(Icons.arrow_back),
          ),
          title: const Text('How to use'),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.view_in_ar_outlined,
                        size: 32,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          'Scan real objects offline on your phone and inspect '
                          'or export them in 3D as .PLY and .OBJ files.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                _SectionLabel('STEP-BY-STEP GUIDE'),
                const SizedBox(height: 10),
                const _GuideStepCard(
                  step: '1',
                  icon: Icons.wb_sunny_outlined,
                  title: 'Pick a well-lit, matte object',
                  description:
                      'Place the object in bright, even light. Textured and '
                      'matte surfaces scan much more accurately than mirrors, '
                      'clear glass, or blank white walls.',
                ),
                const _GuideStepCard(
                  step: '2',
                  icon: Icons.tune_outlined,
                  title: 'Check device & start a scan',
                  description:
                      'Tap New scan on Home. ScanForge automatically selects '
                      'the best mode your device supports (ARCore Depth, ARCore '
                      'tracking, or standard camera) and lets you name the scan.',
                ),
                const _GuideStepCard(
                  step: '3',
                  icon: Icons.cameraswitch_outlined,
                  title: 'Move slowly around the object',
                  description:
                      'Hold steady until tracking locks, then orbit smoothly '
                      'around the object while keeping it centered. Capture '
                      '15–40 frames from slightly different angles.',
                ),
                const _GuideStepCard(
                  step: '4',
                  icon: Icons.touch_app_outlined,
                  title: 'Explore your 3D view',
                  description:
                      'Tap Finish to open the project and build the 3D view. '
                      'Drag with 1 finger to orbit, pinch or scroll to zoom, '
                      'drag with 2 fingers to pan, and double-tap to reset. '
                      'Switch between Mesh, Points, and Wireframe anytime.',
                ),
                const _GuideStepCard(
                  step: '5',
                  icon: Icons.download_outlined,
                  title: 'Export .PLY or .OBJ',
                  description:
                      'Use Export .PLY or Export .OBJ on Project Details (or '
                      'the save icon in Full 3D) to write standard 3D mesh files '
                      'for Blender, MeshLab, or other 3D tools.',
                ),
                const SizedBox(height: 18),
                _SectionLabel('CAPTURE MODES'),
                const SizedBox(height: 10),
                const _ModeExplainCard(
                  title: 'RGB + depth (ARCore)',
                  detail:
                      'Uses ARCore Depth API for true metric scale and dense '
                      '3D surface fusion.',
                ),
                const _ModeExplainCard(
                  title: 'RGB + ARCore tracking',
                  detail:
                      'Uses 6DoF ARCore poses, sparse 3D feature points, and '
                      'multi-view triangulation when Depth API is unavailable.',
                ),
                const _ModeExplainCard(
                  title: 'RGB only (camera + motion)',
                  detail:
                      'Works on any camera phone using CameraX and motion '
                      'sensors for photogrammetry-based 3D estimation.',
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () => context.push('/scan/setup'),
                  icon: const Icon(Icons.add_a_photo_outlined),
                  label: const Text('Start a scan'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () => context.go('/'),
                  icon: const Icon(Icons.home_outlined),
                  label: const Text('Back to Home'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.labelMedium?.copyWith(
        letterSpacing: 1.4,
        color: theme.colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _GuideStepCard extends StatelessWidget {
  const _GuideStepCard({
    required this.step,
    required this.icon,
    required this.title,
    required this.description,
  });

  final String step;
  final IconData icon;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(12),
            ),
            alignment: Alignment.center,
            child: Text(
              step,
              style: theme.textTheme.titleSmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 18, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  description,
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
    );
  }
}

class _ModeExplainCard extends StatelessWidget {
  const _ModeExplainCard({required this.title, required this.detail});

  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            detail,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}
