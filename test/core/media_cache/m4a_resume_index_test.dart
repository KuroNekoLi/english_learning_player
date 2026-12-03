import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:english_learning_player/core/media_cache/cache_factory_native.dart';
import 'package:english_learning_player/core/media_cache/cache_policy.dart';
import 'package:english_learning_player/core/media_cache/media_cache_manager.dart';
import 'package:english_learning_player/core/media_cache/media_cache_playback_gateway.dart';
import 'package:english_learning_player/core/media_cache/native_cache_playback_gateway.dart';
import 'package:english_learning_player/core/media_cache/native_range_reader.dart';
import 'package:english_learning_player/core/media_cache/range_fetcher.dart';
import 'package:english_learning_player/core/media_cache/remote_playback_descriptor.dart';

import '../../fakes/fake_cache_backend.dart';

import 'package:english_learning_player/core/media_cache/m4a_resume_index.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> u32(int n) => (ByteData(4)..setUint32(0, n)).buffer.asUint8List();
List<int> u64(int n) => (ByteData(8)..setUint64(0, n)).buffer.asUint8List();
List<int> ints(List<int> ns) => ns.expand(u32).toList();
List<int> atom(String type, List<int> data) => [
  ...u32(data.length + 8),
  ...type.codeUnits,
  ...data,
];

/// Four variable-size samples, two chunks, distinct durations and a gap.
Uint8List fixture({
  bool wide = false,
  bool edit = false,
  bool fragmented = false,
  bool invalidOffset = false,
  bool external = false,
  bool complexEdit = false,
  bool invalidSizes = false,
  int gap = 30,
}) {
  List<int> movie(int base) {
    final stbl = atom('stbl', [
      ...atom('stsd', [
        ...ints([0, 1]),
        ...atom('mp4a', [0, 0, 0, 0, 0, 0, 0, 1]),
      ]),
      ...atom('stts', ints([0, 2, 2, 1000, 2, 2000])),
      ...atom('stsz', ints([0, 0, 4, 3, invalidSizes ? 0 : 7, 11, 13])),
      ...atom('stsc', ints([0, 1, 1, 2, 1])),
      ...atom(wide ? 'co64' : 'stco', [
        ...ints([0, 2]),
        ...(wide ? u64(base) : u32(base)),
        ...(wide
            ? u64(invalidOffset ? base + 5000 : base + gap)
            : u32(invalidOffset ? base + 5000 : base + gap)),
      ]),
    ]);
    final minf = atom('minf', [
      ...atom(
        'dinf',
        atom('dref', [
          ...ints([0, 1]),
          ...atom('url ', ints([external ? 0 : 1])),
        ]),
      ),
      ...stbl,
    ]);
    return atom('moov', [
      ...atom('mvhd', ints([0, 0, 0, 1000])),
      if (fragmented) ...atom('mvex', []),
      ...atom('trak', [
        if (edit || complexEdit)
          ...atom(
            'edts',
            atom('elst', ints([0, complexEdit ? 2 : 1, 5000, 1000, 65536])),
          ),
        ...atom('mdia', [
          ...atom('mdhd', ints([0, 0, 0, 1000])),
          ...atom('hdlr', [
            ...ints([0, 0]),
            ...'soun'.codeUnits,
          ]),
          ...minf,
        ]),
      ]),
    ]);
  }

  final ftyp = atom('ftyp', 'M4A '.codeUnits);
  final moov = movie(ftyp.length + movie(0).length + 8);
  return Uint8List.fromList([
    ...ftyp,
    ...moov,
    ...atom('mdat', List.filled(gap + 100, 42)),
  ]);
}

int mdatStart(Uint8List data) {
  final b = ByteData.sublistView(data);
  var at = 0;
  while (at < data.length) {
    if (String.fromCharCodes(data.sublist(at + 4, at + 8)) == 'mdat') {
      return at + 8;
    }
    at += b.getUint32(at);
  }
  throw StateError('fixture invalid');
}

final class _Fetcher implements RangeFetcher {
  _Fetcher(this.data);
  final Uint8List data;
  final requests = <(int, int)>[];
  @override
  Future<Uint8List> fetch(
    RemotePlaybackDescriptor d,
    int start,
    int end,
    RangeCancellation cancellation,
  ) async {
    cancellation.check();
    requests.add((start, end));
    return Uint8List.sublistView(data, start, end);
  }
}

void main() {
  test('gateway prefetch uses cached version-bound index and only one origin chunk', () async {
    final data = fixture(gap: 1200);
    const chunk = 512;
    final fetcher = _Fetcher(data);
    final manager = MediaCacheManager(
      FakeCacheBackend(),
      CachePolicy(maxBytes: 16384, chunkBytes: chunk),
    );
    final cache = NativeMediaCache(
      manager,
      NativeRangeReader(manager, fetcher),
    );
    final gateway = NativeCachePlaybackGateway(() async => cache);
    addTearDown(cache.close);
    RemotePlaybackDescriptor descriptor(String hash) =>
        RemotePlaybackDescriptor(
          profileId: 'fixture',
          cloudUid: 'fixture',
          materialId: 'fixture',
          sha256: hash,
          byteLength: data.length,
          mediaType: 'audio/mp4',
          storagePath: 'fixture',
          uri: Uri.https('fixture.invalid', 'audio'),
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        );
    final d = descriptor(sha256.convert(data).toString());
    var allow = true;
    var received = 0, charged = 0;
    Future<int> warm(RemotePlaybackDescriptor d) => gateway.prefetchFirstChunk(
      d,
      isCurrent: (_) async => allow,
      cancellation: PrewarmCancellation(),
      reserve: (bytes) {
        charged += bytes;
        return bytes <= chunk;
      },
      resumePositionMs: 3000,
      onOriginReceived: (bytes) => received += bytes,
    );
    final target =
        m4aResumeByteOffset(data, data.length, 3000)! ~/ chunk * chunk;
    expect(target, greaterThan(chunk));
    expect(await warm(d), chunk); // no cached index: prefix only
    expect(fetcher.requests, [(0, chunk)]);
    final end = (target + chunk).clamp(target, data.length);
    expect(await warm(d), end - target); // exact resume chunk
    expect(fetcher.requests, [(0, chunk), (target, end)]);
    expect(charged, received);
    expect(await warm(d), 0); // target already cached
    expect(fetcher.requests, hasLength(2));
    final replacement = descriptor(List.filled(64, 'b').join());
    expect(await warm(replacement), chunk); // no reuse of old version's index
    expect(fetcher.requests.last, (0, chunk));
    allow = false;
    expect(await warm(d), 0);
    expect(fetcher.requests, hasLength(3));
  });

  for (final wide in [false, true]) {
    test(
      'variable samples and duration runs with ${wide ? 'co64' : 'stco'}',
      () {
        final data = fixture(wide: wide), base = mdatStart(data);
        for (final pair in [
          (1, 0),
          (1000, 3),
          (1999, 3),
          (2000, 30),
          (3999, 30),
          (4000, 41),
          (5999, 41),
        ]) {
          expect(
            m4aResumeByteOffset(data, data.length, pair.$1),
            base + pair.$2,
          );
        }
        expect(m4aResumeByteOffset(data, data.length, 6000), isNull);
        expect(m4aResumeByteOffset(data, data.length, 0), isNull);
      },
    );
  }
  test('normal-rate edit shifts the media time, not a byte ratio', () {
    final data = fixture(edit: true), base = mdatStart(data);
    expect(m4aResumeByteOffset(data, data.length, 1000), base + 30);
    expect(m4aResumeByteOffset(data, data.length, 3000), base + 41);
    expect(m4aResumeByteOffset(data, data.length, 5000), isNull);
  });
  test('unsupported and invalid tables fail closed', () {
    for (final data in [
      fixture(fragmented: true),
      fixture(invalidOffset: true),
      fixture(external: true),
      fixture(complexEdit: true),
      fixture(invalidSizes: true),
    ]) {
      expect(m4aResumeByteOffset(data, data.length, 3000), isNull);
    }
    final data = fixture();
    for (var i = 0; i < mdatStart(data); i++) {
      expect(
        m4aResumeByteOffset(
          Uint8List.sublistView(data, 0, i),
          data.length,
          1000,
        ),
        isNull,
      );
    }
  });
}
