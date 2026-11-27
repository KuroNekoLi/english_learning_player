import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../library/library_view_model.dart';
import '../library/material_repository.dart';
import '../progress/domain/progress_models.dart';
import '../progress/progress_dependencies.dart';

final playbackHistoryProvider =
    FutureProvider.autoDispose<List<PlaybackHistoryEntry>>((ref) async {
      final progress = await ref.watch(progressRepositoryProvider.future);
      final recentPositions = await progress.recentlyPlayed();
      final materials = await ref.watch(libraryViewModelProvider.future);
      final materialsById = {
        for (final material in materials) material.id: material,
      };
      return List.unmodifiable([
        for (final position in recentPositions)
          if (materialsById[position.materialId] case final material?)
            PlaybackHistoryEntry(material: material, position: position),
      ]);
    });

final class PlaybackHistoryEntry {
  const PlaybackHistoryEntry({required this.material, required this.position});

  final LearningMaterial material;
  final LocalPlaybackPosition position;
}
