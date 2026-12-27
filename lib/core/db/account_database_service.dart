import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../account/account_scope.dart';
import 'account_database_opener.dart';
import 'local_database.dart';

final class AccountDatabaseService
    implements AccountDatabaseOpener, AccountLocalDataResetter {
  const AccountDatabaseService({required this._supportDirectory});

  final Directory _supportDirectory;

  static Future<AccountDatabaseService> createForApplication() async =>
      AccountDatabaseService(
        supportDirectory: await getApplicationSupportDirectory(),
      );

  Future<LocalDatabase> open(AccountScope scope) async {
    final directory = Directory(
      p.join(_supportDirectory.path, 'profiles', scope.storageKey),
    );
    await directory.create(recursive: true);
    return LocalDatabase(
      NativeDatabase.createInBackground(
        File(p.join(directory.path, 'library.sqlite')),
      ),
    );
  }

  @override
  Future<LocalDatabase> openDatabase(AccountScope scope) => open(scope);

  @override
  Future<void> resetLocalData(AccountScope scope) async {
    // Only app-owned paths; never delete the original imported/iCloud files.
    final directories = [
      Directory(p.join(_supportDirectory.path, 'profiles', scope.storageKey)),
      mediaDirectory(scope),
      Directory(
        p.join(
          _supportDirectory.path,
          'elp-cloud-downloads',
          sha256.convert(scope.cloudUid.codeUnits).toString(),
        ),
      ),
    ];
    for (final directory in directories) {
      final type = await FileSystemEntity.type(
        directory.path,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) continue;
      if (type != FileSystemEntityType.directory) {
        throw StateError('Unexpected local storage entry.');
      }
      await directory.delete(recursive: true);
    }
  }

  Directory mediaDirectory(AccountScope scope) =>
      Directory(p.join(_supportDirectory.path, 'media', scope.storageKey));

  File resolveMediaFile(AccountScope scope, String relativePath) {
    final normalized = p.normalize(relativePath);
    final parts = p.split(normalized);
    if (p.isAbsolute(relativePath) ||
        parts.length != 3 ||
        parts[0] != 'media' ||
        parts[1] != scope.storageKey ||
        parts[2].isEmpty ||
        parts[2] == '.' ||
        parts[2] == '..') {
      throw const FormatException('Media path is outside its account scope.');
    }
    return File(p.join(mediaDirectory(scope).path, parts[2]));
  }
}
