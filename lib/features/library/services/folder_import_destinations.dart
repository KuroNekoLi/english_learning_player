import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import '../domain/folder_import_choice.dart';
import '../domain/library_folder_repository.dart';

String folderImportName(String name) => unorm.nfc(name.trim()).toLowerCase();

Future<Map<String, String>> resolveFolderImportDestinations({
  required LibraryFolderRepository repository,
  required FolderImportChoiceRepository? choiceRepository,
  required Map<FolderImportChoiceKey, String> choices,
  required String bindingId,
  required Iterable<String> relativePaths,
  required String? sourceName,
  required String fallbackName,
  required Map<String, String> materialTitles,
  required List<FolderImportConflict> conflicts,
}) async {
  final directories = {''};
  for (final path in relativePaths) {
    var directory = p.posix.dirname(path);
    while (directory != '.' && directories.add(directory)) {
      directory = p.posix.dirname(directory);
    }
  }
  // A path is a strict prefix of every descendant path.
  final ordered = directories.toList()..sort();
  final existing = {
    for (final folder in await repository.listFolders()) folder.id: folder,
  };
  final ids = <String, String>{};
  for (final directory in ordered) {
    final root = directory.isEmpty;
    final parentPath = root ? '' : p.posix.dirname(directory);
    final parent = root ? null : ids[parentPath == '.' ? '' : parentPath];
    if (!root && parent == null) continue;

    final digest = sha256.convert(utf8.encode('$bindingId\u0000$directory'));
    final stableId = 'import-${digest.toString().substring(0, 32)}';
    final previous = existing[stableId];
    final key = (relativePath: directory, kind: 'folder');
    final remembered = existing[choices[key]];
    if (remembered != null) {
      ids[directory] = remembered.id;
      continue;
    }

    final title = root
        ? sourceName ?? previous?.title ?? fallbackName
        : p.posix.basename(directory);
    final normalized = folderImportName(title);
    final matches = existing.values
        .where(
          (folder) =>
              folder.parentId == parent &&
              folderImportName(folder.title) == normalized,
        )
        .toList();
    String id;
    if (previous != null && matches.any((folder) => folder.id == stableId)) {
      id = stableId;
    } else if (matches.length == 1) {
      id = matches.single.id;
    } else if (matches.length > 1) {
      final options = <String, String>{};
      for (final (index, folder) in matches.indexed) {
        final ids = await repository.materialIds(folder.id);
        final examples = [
          for (final id in ids) ?materialTitles[id],
          for (final child in existing.values)
            if (child.parentId == folder.id) child.title,
        ].take(2).join('、');
        options[folder.id] =
            '${folder.title}（${index + 1}）· ${folder.materialCount} 份教材'
            '${examples.isEmpty ? '' : '\n$examples'}';
      }
      conflicts.add(
        FolderImportConflict(bindingId: bindingId, key: key, options: options),
      );
      continue;
    } else {
      id = stableId;
      if (previous != null && previous.parentId != parent) {
        // The legacy importer put first-level directories at the library root.
        await repository.moveFolder(id, parent);
      }
      if (previous == null || previous.title != title) {
        await repository.createFolder(title, id: id, parentId: parent);
      }
    }
    ids[directory] = id;
    await choiceRepository?.remember(bindingId, key, id);
  }
  return ids;
}
