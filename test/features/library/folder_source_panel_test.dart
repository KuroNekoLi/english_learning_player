import 'package:english_learning_player/core/platform/folder_access_gateway.dart';
import 'package:english_learning_player/core/platform/folder_access_gateway_provider.dart';
import 'package:english_learning_player/features/library/folder_source_panel.dart';
import 'package:english_learning_player/features/library/folder_source_view_model.dart';
import 'package:english_learning_player/features/library/domain/folder_import_choice.dart';
import 'package:english_learning_player/features/library/services/folder_import_reconciler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_folder_access_gateway.dart';

void main() {
  testWidgets('chooses an existing folder from the import conflict dialog', (
    tester,
  ) async {
    final gateway = FakeFolderAccessGateway([]);
    addTearDown(gateway.dispose);
    final choices = _Choices();
    const conflict = FolderImportConflict(
      bindingId: 'test-binding',
      key: (relativePath: '娛樂與媒體', kind: 'folder'),
      options: {'first': '娛樂與媒體（1）', 'second': '娛樂與媒體（2）'},
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          folderAccessGatewayProvider.overrideWithValue(gateway),
          folderImportChoiceRepositoryProvider.overrideWith(
            (ref) async => choices,
          ),
          reconcileFolderInventoryProvider.overrideWithValue(
            (_, _) async => FolderReconciliationResult(
              importedAudio: 0,
              renamedAudio: 0,
              duplicateAudio: 0,
              importedSubtitles: 0,
              pendingDownload: 0,
              ambiguousSubtitles: 0,
              failures: 0,
              missingSourceEntries: 0,
              conflicts: choices.selected == null ? [conflict] : [],
            ),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: FolderSourcePanel())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('選擇資料夾'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('處理匯入衝突（1）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('娛樂與媒體（2）'));
    await tester.pumpAndSettle();
    expect(choices.selected, 'second');
    expect(find.text('處理匯入衝突（1）'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('T-FOLDER-10 macOS panel reports pending iCloud entries', (
    tester,
  ) async {
    final gateway = FakeFolderAccessGateway([
      (
        relativePath: 'lesson.m4a',
        status: FolderEntryStatus.available,
        byteLength: 10,
        modifiedAt: null,
      ),
      (
        relativePath: 'lesson.en.srt',
        status: FolderEntryStatus.pendingDownload,
        byteLength: null,
        modifiedAt: null,
      ),
    ]);
    addTearDown(gateway.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          folderAccessGatewayProvider.overrideWithValue(gateway),
          reconcileFolderInventoryProvider.overrideWithValue(
            ignoreFolderImport,
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: FolderSourcePanel())),
      ),
    );
    await tester.pump();

    expect(find.text('選擇資料夾'), findsOneWidget);
    await tester.tap(find.text('選擇資料夾'));
    await tester.pumpAndSettle();

    expect(find.text('Test source'), findsOneWidget);
    expect(find.text('可讀取 1 個檔案，1 個仍在下載'), findsOneWidget);
    expect(find.text('重新掃描'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}

final class _Choices implements FolderImportChoiceRepository {
  String? selected;

  @override
  Future<String> resolveBinding(
    String bindingId,
    String sourceIdentity,
  ) async => bindingId;

  @override
  Future<Map<FolderImportChoiceKey, String>> choices(String bindingId) async =>
      const {};

  @override
  Future<Map<String, String>> originalMaterialTitles() async => const {};

  @override
  Future<void> remember(
    String bindingId,
    FolderImportChoiceKey key,
    String selection,
  ) async {
    selected = selection;
  }
}
