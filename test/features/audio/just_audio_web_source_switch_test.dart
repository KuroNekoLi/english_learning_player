@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/just_audio_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

String makeAudio(int seconds) {
  const sampleRate = 8000;
  final sampleBytes = seconds * sampleRate * 2;
  final bytes = Uint8List(44 + sampleBytes);
  final data = ByteData.sublistView(bytes);
  void text(int offset, String value) =>
      bytes.setRange(offset, offset + value.length, value.codeUnits);
  text(0, 'RIFF');
  data.setUint32(4, 36 + sampleBytes, Endian.little);
  text(8, 'WAVEfmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, sampleBytes, Endian.little);
  return web.URL.createObjectURL(
    web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: 'audio/wav')),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('real Chrome decoder replaces A with B and back to A', () async {
    final engine = JustAudioAdapter();
    final a = makeAudio(6);
    final b = makeAudio(2);
    addTearDown(() async {
      await engine.dispose();
      web.URL.revokeObjectURL(a);
      web.URL.revokeObjectURL(b);
    });
    Future<void> load(String id, String url, int milliseconds) async {
      await engine.load(MediaSource(materialId: id, uri: Uri.parse(url)));
      expect(engine.snapshot.materialId, id);
      expect(engine.snapshot.durationMs, milliseconds);
      expect(engine.snapshot.positionMs, 0);
    }

    await load('a', a, 6000);
    await engine.seekTo(const Duration(seconds: 4));
    await load('b', b, 2000);
    await load('a', a, 6000);
  }, timeout: const Timeout(Duration(seconds: 30)));
  test('real Chrome repeats a non-zero cue on the original timeline', () async {
    final engine = JustAudioAdapter();
    final audio = makeAudio(8);
    addTearDown(() async {
      await engine.dispose();
      web.URL.revokeObjectURL(audio);
    });
    await engine.load(MediaSource(materialId: 'loop', uri: Uri.parse(audio)));
    await engine.setSentenceLoop(TimeRange(3000, 4300));
    await engine.seekTo(const Duration(milliseconds: 3000));
    final observed = <int>[];
    final sub = engine.snapshots.listen((s) {
      if (s.playing) observed.add(s.positionMs);
    });
    addTearDown(sub.cancel);
    await engine.play();
    await Future<void>.delayed(const Duration(milliseconds: 3800));
    await engine.pause();
    expect(observed, isNotEmpty);
    expect(
      observed.where((ms) => ms < 2980 || ms > 4550),
      isEmpty,
      reason: 'playing positions: $observed',
    );
    expect(
      Iterable<int>.generate(observed.length - 1)
          .any((i) => observed[i] - observed[i + 1] > 600),
      isTrue,
      reason: 'expected a full repeat, observed $observed',
    );
    await engine.setSentenceLoop(null);
    await engine.seekTo(const Duration(milliseconds: 4600));
    await engine.play();
    await engine.snapshots
        .firstWhere((s) => s.positionMs > 4700)
        .timeout(const Duration(seconds: 3));
    await engine.pause();
  }, timeout: const Timeout(Duration(seconds: 30)));
}
