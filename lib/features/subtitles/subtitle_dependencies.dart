import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_scope_providers.dart';
import '../../core/db/account_database_providers.dart';
import 'data/sqlite_standalone_subtitle_file_store.dart';
import 'domain/standalone_subtitle_file_repository.dart';
import 'services/subtitle_file_picker.dart';

final subtitleFilePickerProvider = Provider<SubtitleFilePicker>(
  (ref) => SubtitleFilePicker(),
);

final standaloneSubtitleFileRepositoryProvider =
    FutureProvider<StandaloneSubtitleFileRepository>((ref) async {
      final scope = ref.watch(accountScopeProvider);
      final database = await ref.watch(localDatabaseProvider.future);
      return SqliteStandaloneSubtitleFileStore(scope, database);
    }, retry: (_, _) => null);
