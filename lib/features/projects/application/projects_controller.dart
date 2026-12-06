import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/project_repository.dart';
import '../domain/scan_project.dart';

final projectsProvider =
    AsyncNotifierProvider<ProjectsNotifier, List<ScanProject>>(
      ProjectsNotifier.new,
    );

class ProjectsNotifier extends AsyncNotifier<List<ScanProject>> {
  @override
  Future<List<ScanProject>> build() {
    return ref.watch(projectRepositoryProvider).list();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(
      () => ref.read(projectRepositoryProvider).list(),
    );
  }

  Future<void> delete(String id) async {
    await ref.read(projectRepositoryProvider).delete(id);
    await refresh();
  }
}

final projectByIdProvider = FutureProvider.autoDispose
    .family<ScanProject?, String>((ref, id) {
      return ref.watch(projectRepositoryProvider).getById(id);
    });
