import 'dart:convert';

import '../../../core/audio/audio_engine.dart';
import '../../library/material_repository.dart';
import '../../player/services/material_playback_loader.dart';
import '../../subtitles/domain/subtitle_models.dart';
import 'news_catalog.dart';

/// The debug gateway serves one complete recording and the matching transcript.
final class PreviewRecordingLoader implements MaterialPlaybackLoader {
  const PreviewRecordingLoader(this.article);
  final Article article;

  @override
  Future<MaterialPlaybackBundle> load(LearningMaterial material) async {
    final audio = article.previewRecording!;
    final raw = utf8.encode(article.previewSrt!);
    SubtitleTrack track(String tag, String Function(int) text) => SubtitleTrack(
      id: '${material.id}-$tag',
      ownerId: material.ownerId,
      materialId: material.id,
      languageTag: tag,
      sourceName: 'preview-$tag.srt',
      originalBytes: raw,
      revision: 1,
      offsetMs: 0,
      selectionMode: SubtitleSelectionMode.automatic,
      isSelected: true,
      cues: [
        for (final (i, start) in article.starts.indexed)
          SubtitleCue(
            id: 'preview-$i-$tag',
            sequence: i + 1,
            startMs: start,
            endMs: article.ends[i],
            text: text(i),
          ),
      ],
    );
    return MaterialPlaybackBundle(
      material: material,
      source: MediaSource(materialId: material.id, uri: audio),
      isPreview: true,
      subtitleTracks: [
        track('en', (i) => article.story.lines[i].english),
        track('zh-TW', (i) => article.story.lines[i].chinese),
      ],
    );
  }
}
