import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../player/playback_prewarm_provider.dart';
import '../../player/player_view_model.dart';
import '../../player/recent_playback_provider.dart';
import '../../player/services/playback_prewarm_coordinator.dart';
import '../domain/material_repository.dart';

/// Page-owned dependencies; the reusable material list does not require a
/// Riverpod container when speculative playback is unavailable.
final class LibraryPrewarmBinding {
  const LibraryPrewarmBinding({
    required this.coordinator,
    required this.recent,
    required this.playerBusy,
  });

  final PlaybackPrewarmCoordinator coordinator;
  final LearningMaterial? recent;
  final bool playerBusy;

  static LibraryPrewarmBinding? watch(WidgetRef ref) {
    final coordinator = ref.watch(playbackPrewarmProvider);
    if (coordinator == null) return null;
    final busy = ref.watch(
      playerViewModelProvider.select(
        (s) => s.isLoading || s.playback?.playing == true,
      ),
    );
    final recent = ref.watch(recentPlaybackProvider).asData?.value;
    return LibraryPrewarmBinding(
      coordinator: coordinator,
      recent:
          recent != null &&
              recent.positionMs > 0 &&
              (recent.material.durationMs == null ||
                  recent.positionMs < recent.material.durationMs!)
          ? recent.material
          : null,
      playerBusy: busy,
    );
  }
}
