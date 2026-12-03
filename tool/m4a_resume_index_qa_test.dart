// Explicit offline QA; uses installed ffmpeg/ffprobe and temp files only.
// flutter test --no-pub tool/m4a_resume_index_qa_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:english_learning_player/core/media_cache/m4a_resume_index.dart';
import 'package:flutter_test/flutter_test.dart';

Future<String> run(String cmd, List<String> args) async {
  final result = await Process.run(cmd, args);
  if (result.exitCode != 0) throw StateError('$cmd failed: ${result.stderr}');
  return result.stdout as String;
}

void main() {
  test('real VBR AAC packet offsets match ffprobe with priming edit list', () async {
    final root = await Directory.systemTemp.createTemp('elp-aac-index-');
    try {
      final front = '${root.path}/front.m4a', tail = '${root.path}/tail.m4a';
      await run('ffmpeg', [
        '-nostdin',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'anoisesrc=sample_rate=44100:amplitude=0.3:seed=12345',
        '-t',
        '120',
        '-c:a',
        'aac',
        '-q:a',
        '2',
        '-movflags',
        '+faststart',
        front,
      ]);
      await run('ffmpeg', [
        '-nostdin',
        '-v',
        'error',
        '-i',
        front,
        '-c:a',
        'copy',
        tail,
      ]);
      final file = File(front);
      final length = await file.length();
      final handle = await file.open();
      final prefix = await handle.read(256 * 1024);
      await handle.close();
      final probe = jsonDecode(
        await run('ffprobe', [
          '-v',
          'error',
          '-select_streams',
          'a:0',
          '-show_entries',
          'packet=pts_time,duration_time,pos,size',
          '-of',
          'json',
          front,
        ]),
      ) as Map;
      final packets = (probe['packets'] as List).cast<Map>();
      expect(packets.map((p) => p['size']).toSet().length, greaterThan(20));
      for (final ms in [1, 1000, 3210, 15001, 45000, 89000, 119000]) {
        final packet = packets.lastWhere(
          (p) => double.parse(p['pts_time'] as String) <= ms / 1000,
        );
        final expected = int.parse(packet['pos'] as String);
        expect(
          m4aResumeByteOffset(prefix, length, ms),
          expected,
          reason: 'position $ms',
        );
      }
      final raw = await File(tail).open();
      final tailPrefix = await raw.read(256 * 1024);
      final tailLength = await raw.length();
      await raw.close();
      expect(m4aResumeByteOffset(tailPrefix, tailLength, 45000), isNull);
      expect(
        m4aResumeByteOffset(
          Uint8List.sublistView(prefix, 0, 128),
          length,
          45000,
        ),
        isNull,
      );
      expect(m4aResumeByteOffset(prefix, length, 120001), isNull);
      // ignore: avoid_print
      print(
        'ELP_M4A_INDEX_QA packets=${packets.length} distinctSizes=${packets.map((p) => p["size"]).toSet().length} matched=7 prefixBytes=${prefix.length} fileBytes=$length',
      );
    } finally {
      await root.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
