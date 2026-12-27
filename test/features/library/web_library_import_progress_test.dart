import 'dart:async';

import 'package:english_learning_player/features/library/presentation/pages/library_page.dart';
import 'package:english_learning_player/features/library/presentation/pages/library_folder_page.dart';
import 'package:english_learning_player/features/library/library_folder_view_model.dart';
import 'package:english_learning_player/features/library/domain/library_folder_repository.dart';
import 'package:english_learning_player/features/library/library_view_model.dart';
import 'package:english_learning_player/features/library/services/media_selection_import_service.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_library_folder_repository.dart';

void main() {
  testWidgets('Web library shows per-file progress while import is pending', (
    tester,
  ) async {
    final completion = Completer<MediaSelectionImportResult?>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryFolderRepositoryProvider.overrideWith(
            (ref) async => FakeLibraryFolderRepository(),
          ),
          libraryViewModelProvider.overrideWith((ref) async => []),
          libraryImportProvider.overrideWith((ref) {
            return ({onProgress}) {
              onProgress?.call([
                const MediaFileImportProgress(
                  sourceName: 'lesson.m4a',
                  bytesCopied: 500,
                  totalBytes: 1000,
                  status: MediaFileImportStatus.importing,
                ),
              ]);
              return completion.future;
            };
          }),
        ],
        child: const MaterialApp(home: WebLibraryPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('新增'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('匯入媒體'));
    await tester.pumpAndSettle();

    expect(find.text('lesson'), findsOneWidget);
    expect(find.text('正在匯入音訊 · 50%'), findsOneWidget);
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.byType(CircularProgressIndicator),
          )
          .value,
      0.5,
    );

    completion.complete(
      MediaSelectionImportResult(
        importedMaterials: const <LearningMaterial>[],
        subtitlesImported: 0,
        ambiguousSubtitles: 0,
        audioFailures: 0,
        subtitleFailures: 0,
        unmatchedSubtitles: 0,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('lesson'), findsNothing);
    expect(find.textContaining('音訊 0 個、字幕 0 條'), findsOneWidget);
  });

  testWidgets('media imported from a child folder is placed in that folder', (
    tester,
  ) async {
    final repository = FakeLibraryFolderRepository();
    await repository.createFolder('課程');
    await repository.createFolder('第一章', parentId: 'folder-0');
    final child = LibraryFolder(
      id: 'folder-1',
      title: '第一章',
      parentId: 'folder-0',
      materialCount: 0,
    );
    final materials = <LearningMaterial>[];
    final imported = LearningMaterial(
      id: 'new-lesson',
      ownerId: 'local-default',
      title: 'New lesson',
      audioAssetId: 'asset-1',
      status: MaterialStatus.localReady,
      createdAt: DateTime.utc(2026),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryViewModelProvider.overrideWith((ref) async => materials),
          libraryFolderRepositoryProvider.overrideWith(
            (ref) async => repository,
          ),
          libraryImportProvider.overrideWith((ref) {
            return ({onProgress}) async {
              onProgress?.call([
                const MediaFileImportProgress(
                  sourceName: 'new-lesson.m4a',
                  bytesCopied: 100,
                  totalBytes: 100,
                  status: MediaFileImportStatus.completed,
                ),
              ]);
              materials.add(imported);
              return MediaSelectionImportResult(
                importedMaterials: [imported],
                subtitlesImported: 0,
                ambiguousSubtitles: 0,
                audioFailures: 0,
                subtitleFailures: 0,
                unmatchedSubtitles: 0,
              );
            };
          }),
        ],
        child: MaterialApp(home: LibraryFolderPage(folder: child)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('匯入媒體至此資料夾'));
    await tester.pumpAndSettle();

    expect(await repository.materialIds('folder-1'), {'new-lesson'});
    expect(find.text('New lesson'), findsOneWidget);
    expect(find.textContaining('已匯入 1 個教材至「第一章」'), findsOneWidget);
  });

  testWidgets('library plus menu links subtitles and creates usable folders', (
    tester,
  ) async {
    final repository = FakeLibraryFolderRepository();
    final material = LearningMaterial(
      id: 'lesson',
      ownerId: 'local-default',
      title: 'Lesson',
      audioAssetId: 'asset',
      status: MaterialStatus.localReady,
      createdAt: DateTime.utc(2026),
    );
    LearningMaterial? subtitleTarget;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryViewModelProvider.overrideWith((ref) async => [material]),
          libraryFolderRepositoryProvider.overrideWith(
            (ref) async => repository,
          ),
          librarySubtitleImportProvider.overrideWith((ref) {
            return (target) async {
              subtitleTarget = target;
              return 2;
            };
          }),
        ],
        child: const MaterialApp(home: WebLibraryPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('新增'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('匯入字幕'));
    await tester.pumpAndSettle();
    expect(find.text('選擇要加入字幕的教材'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Lesson'),
      ),
    );
    await tester.pumpAndSettle();
    expect(subtitleTarget, material);
    expect(find.text('「Lesson」已匯入 2 條字幕軌。'), findsOneWidget);

    await tester.tap(find.byTooltip('新增'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新增資料夾'));
    await tester.pumpAndSettle();
    final create = find.widgetWithText(FilledButton, '建立');
    await tester.enterText(find.byType(TextField), '   ');
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    await tester.enterText(find.byType(TextField), ' 精聽 ');
    await tester.pumpAndSettle();
    await tester.tap(create);
    await tester.pumpAndSettle();
    await tester.tap(find.text('精聽'));
    await tester.pumpAndSettle();
    expect(find.text('此資料夾尚無教材'), findsOneWidget);

    await tester.tap(find.byTooltip('從教材庫加入教材'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Lesson'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Lesson'), findsOneWidget);
    expect(await repository.materialIds('folder-0'), {'lesson'});
  });
  testWidgets(
    'row menu saves a rename, moves to a folder and requires delete confirmation',
    (tester) async {
      final repository = FakeLibraryFolderRepository();
      await repository.createFolder('精聽');
      final material = LearningMaterial(
        id: 'lesson',
        ownerId: 'local-default',
        title: 'Lesson',
        audioAssetId: 'asset',
        status: MaterialStatus.localReady,
        createdAt: DateTime.utc(2026),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryViewModelProvider.overrideWith(
              (ref) async =>
                  repository.deleted.contains(material.id) ? [] : [material],
            ),
            libraryFolderRepositoryProvider.overrideWith(
              (ref) async => repository,
            ),
          ],
          child: const MaterialApp(home: WebLibraryPage()),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> itemAction(String name) async {
        await tester.tap(
          find.descendant(
            of: find.widgetWithText(ListTile, 'Lesson'),
            matching: find.byTooltip('更多選項'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
      }

      await itemAction('重新命名');
      await tester.enterText(find.byType(TextField), '新名稱');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '儲存'));
      await tester.pumpAndSettle();
      expect(repository.titles['lesson'], '新名稱');

      await itemAction('移動');
      await tester.tap(find.widgetWithText(SimpleDialogOption, '精聽'));
      await tester.pumpAndSettle();
      expect(find.text('Lesson'), findsNothing);
      await tester.tap(find.text('精聽'));
      await tester.pumpAndSettle();
      expect(find.text('Lesson'), findsOneWidget);

      await itemAction('刪除');
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(repository.deleted, isEmpty);
      await itemAction('刪除');
      await tester.tap(find.widgetWithText(FilledButton, '刪除'));
      await tester.pumpAndSettle();
      expect(repository.deleted, {'lesson'});
      expect(find.text('Lesson'), findsNothing);
    },
  );
}
