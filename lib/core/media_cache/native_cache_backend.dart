import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'cache_backend.dart';
import 'cache_index.dart';
import 'cache_key.dart';

/// Exclusive, app-private directory; one manager owns it at a time.
/// Payload is flushed and renamed before metadata becomes visible.
final class NativeCacheBackend
    implements CacheBackend, CacheAccounting, CacheCleanupJournal {
  NativeCacheBackend(this.root);
  final Directory root;
  final _index = <ChunkId, CacheEntry>{};
  static const _metaLimit = 2048;

  // Covers both metadata copies during atomic metadata replacement.
  // Filesystem block allocation and directory overhead are not measured.
  @override
  int charge(int payloadBytes) => payloadBytes + 2 * _metaLimit;

  String _stem(ChunkId id) =>
      '${id.key.scope}-${id.key.value}-${id.chunkBytes}-${id.index}';
  File _file(ChunkId id, String extension) =>
      File(p.join(root.path, '${_stem(id)}.$extension'));

  Map<String, Object> _encode(CacheEntry e) => {
    'scope': e.id.key.scope,
    'material': e.id.key.material,
    'version': e.id.key.version,
    'key': e.id.key.value,
    'chunkBytes': e.id.chunkBytes,
    'index': e.id.index,
    'length': e.length,
    'digest': e.digest,
    'access': e.lastAccess.millisecondsSinceEpoch,
    'pending': e.pendingDelete,
  };

  CacheEntry _decode(String input) {
    final m = jsonDecode(input) as Map<String, dynamic>;
    final key = CacheKey.restore(
      scope: m['scope'] as String,
      material: m['material'] as String,
      version: m['version'] as String,
      value: m['key'] as String,
    );
    final size = m['chunkBytes'] as int;
    final index = m['index'] as int;
    final length = m['length'] as int;
    final digest = m['digest'] as String;
    if (size <= 0 ||
        index < 0 ||
        length <= 0 ||
        length > size ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('Invalid cache metadata');
    }
    return CacheEntry(
      id: (key: key, chunkBytes: size, index: index),
      length: length,
      digest: digest,
      lastAccess: DateTime.fromMillisecondsSinceEpoch(
        m['access'] as int,
        isUtc: true,
      ),
      pendingDelete: m['pending'] as bool,
    );
  }

  Future<bool> _regular(File file) async =>
      await FileSystemEntity.type(file.path, followLinks: false) ==
      FileSystemEntityType.file;

  Future<void> _remove(FileSystemEntity entity) async {
    final type = await FileSystemEntity.type(entity.path, followLinks: false);
    if (type == FileSystemEntityType.file) {
      await File(entity.path).delete();
    } else if (type == FileSystemEntityType.link) {
      await Link(entity.path).delete();
    }
  }

  @override
  Future<void> recover() async {
    _index.clear();
    await root.create(recursive: true);
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FileSystemException('Cache root is not a private directory');
    }
    final keep = <String>{};
    // The directory contains disposable cache files only, never user media.
    final items = await root.list(followLinks: false).toList();
    final markers = items
        .where((item) => p.basename(item.path).endsWith('.cleanup'))
        .toList();
    final scopes = <String>{};
    final versions = <String>{};
    for (final marker in markers) {
      final name = p.basename(marker.path);
      final scope = RegExp(r'^scope-([a-f0-9]{64})\.cleanup$').firstMatch(name);
      final version = RegExp(
        r'^version-([a-f0-9]{64})-([a-f0-9]{64})\.cleanup$',
      ).firstMatch(name);
      if (scope != null) scopes.add(scope[1]!);
      if (version != null) versions.add('${version[1]}-${version[2]}');
    }
    for (final item in items) {
      if (item is! File || !item.path.endsWith('.json')) continue;
      try {
        if (!await _regular(item) || await item.length() > _metaLimit) continue;
        final e = _decode(await item.readAsString());
        if (p.basename(item.path) != p.basename(_file(e.id, 'json').path) ||
            e.pendingDelete ||
            scopes.contains(e.id.key.scope) ||
            versions.contains('${e.id.key.scope}-${e.id.key.value}')) {
          continue;
        }
        final data = _file(e.id, 'bin');
        if (!await _regular(data) || await data.length() != e.length) continue;
        _index[e.id] = e;
        keep.add(p.basename(item.path));
        keep.add(p.basename(data.path));
      } on FormatException {
        // Invalid metadata is disposable.
      } on TypeError {
        // Invalid metadata is disposable.
      } on FileSystemException {
        // Incomplete publication is disposable.
      } on ArgumentError {
        // Invalid timestamp or identity.
      }
    }
    for (final item in items) {
      if (!markers.contains(item) && !keep.contains(p.basename(item.path))) {
        await _remove(item);
      }
    }
    // Intent remains until all matching and orphan data has been removed.
    for (final marker in markers) {
      await _remove(marker);
    }
  }

  File _scopeMarker(String scope) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(scope)) {
      throw ArgumentError('Invalid cache scope');
    }
    return File(p.join(root.path, 'scope-$scope.cleanup'));
  }

  File _versionMarker(CacheKey key) =>
      File(p.join(root.path, 'version-${key.scope}-${key.value}.cleanup'));

  Future<void> _mark(File file) async {
    await root.create(recursive: true);
    await _atomic(file, const [1]);
  }

  @override
  Future<void> beginScopeCleanup(String scope) => _mark(_scopeMarker(scope));
  @override
  Future<void> finishScopeCleanup(String scope) => _remove(_scopeMarker(scope));
  @override
  Future<void> beginVersionCleanup(CacheKey key) => _mark(_versionMarker(key));
  @override
  Future<void> finishVersionCleanup(CacheKey key) =>
      _remove(_versionMarker(key));

  @override
  Future<List<CacheEntry>> entries() async => _index.values.toList();

  @override
  Future<Uint8List?> read(ChunkId id) async {
    final entry = _index[id];
    if (entry == null) return null;
    final file = _file(id, 'bin');
    try {
      if (!await _regular(file) || await file.length() != entry.length) {
        return null;
      }
      return await file.readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _atomic(File file, List<int> bytes) async {
    final tmp = File('${file.path}.part');
    await _remove(tmp);
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } finally {
      await _remove(tmp);
    }
  }

  Future<void> _metadata(CacheEntry entry) async {
    final bytes = utf8.encode(jsonEncode(_encode(entry)));
    if (bytes.length > _metaLimit) {
      throw const FormatException('Cache metadata too large');
    }
    await _atomic(_file(entry.id, 'json'), bytes);
    _index[entry.id] = entry;
  }

  @override
  Future<void> put(CacheEntry entry, Uint8List bytes) async {
    if (_index.containsKey(entry.id) ||
        bytes.length != entry.length ||
        sha256.convert(bytes).toString() != entry.digest) {
      throw StateError('Invalid cache publication');
    }
    // Caches can be removed by the OS while the app is alive.
    await root.create(recursive: true);
    try {
      await _atomic(_file(entry.id, 'bin'), bytes);
      await _metadata(entry);
    } catch (_) {
      await _remove(_file(entry.id, 'bin'));
      rethrow;
    }
  }

  @override
  Future<void> update(CacheEntry entry) async {
    if (!_index.containsKey(entry.id)) {
      throw StateError('Missing cache metadata');
    }
    await _metadata(entry);
  }

  @override
  Future<void> delete(ChunkId id) async {
    // Remove payload before index; interrupted deletion cannot expose a hit.
    await _remove(_file(id, 'bin'));
    await _remove(_file(id, 'json'));
    _index.remove(id);
  }
}
