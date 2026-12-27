import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';

import '../../../core/files/audio_import_source.dart';

abstract interface class AudioFilePicker {
  Future<List<AudioImportSource>> pickMediaFiles();
}

final class NativeAudioFilePicker implements AudioFilePicker {
  static const _audioFiles = XTypeGroup(
    label: 'Media and subtitles',
    extensions: ['m4a', 'mp3', 'webm', 'srt', 'json'],
    mimeTypes: [
      'audio/mp4',
      'audio/mpeg',
      'video/webm',
      'application/x-subrip',
      'application/json',
    ],
    uniformTypeIdentifiers: [
      'public.mpeg-4-audio',
      'public.mp3',
      'com.subrip.subrip',
      'public.json',
    ],
  );

  @override
  Future<List<AudioImportSource>> pickMediaFiles() async {
    final files = await openFiles(acceptedTypeGroups: [_audioFiles]);
    final sources = <AudioImportSource>[];
    for (final file in files) {
      sources.add(
        AudioImportSource(
          sourceKey: sha256.convert(utf8.encode(file.path)).toString(),
          name: file.name,
          openRead: file.openRead,
          byteLength: await file.length(),
        ),
      );
    }
    return List.unmodifiable(sources);
  }
}
