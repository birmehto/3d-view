import 'package:go_router/go_router.dart';

import '../features/guide/presentation/how_to_use_screen.dart';
import '../features/projects/presentation/home_screen.dart';
import '../features/projects/presentation/project_details_screen.dart';
import '../features/scanner/presentation/new_scan_screen.dart';
import '../features/scanner/presentation/scan_screen.dart';
import '../features/viewer3d/presentation/model_3d_screen.dart';

final appRouter = GoRouter(
  initialLocation: '/',
  routes: [
    GoRoute(path: '/', builder: (context, state) => const HomeScreen()),
    GoRoute(
      path: '/how-to-use',
      builder: (context, state) => const HowToUseScreen(),
    ),
    GoRoute(
      path: '/scan/setup',
      builder: (context, state) => const NewScanScreen(),
    ),
    GoRoute(
      path: '/scan/live/:projectId',
      builder: (context, state) =>
          ScanScreen(projectId: state.pathParameters['projectId']!),
    ),
    GoRoute(
      path: '/projects/:projectId',
      builder: (context, state) =>
          ProjectDetailsScreen(projectId: state.pathParameters['projectId']!),
    ),
    GoRoute(
      path: '/projects/:projectId/view3d',
      builder: (context, state) =>
          Model3DScreen(projectId: state.pathParameters['projectId']!),
    ),
  ],
);
