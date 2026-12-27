import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'playback_log_store_contract.dart';

PlaybackLogStore createStore() => _NativeStore();

final class _NativeStore implements PlaybackLogStore {
  Future<File> _file() async {
    final base = await getApplicationSupportDirectory();
    return File('${base.path}/playback-diagnostics/events.jsonl');
  }

  @override
  Future<String> read() async {
    final file = await _file();
    return await file.exists() ? file.readAsString() : '';
  }

  @override
  Future<void> write(String content) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final temp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await temp.writeAsString(content, flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}
