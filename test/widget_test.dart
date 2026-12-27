import 'package:english_learning_player/features/library/domain/cloud_material_criteria.dart';
import 'package:english_learning_player/features/player/playback_history_provider.dart';
import 'package:english_learning_player/features/sync/firebase_sync_dependencies.dart';
import 'package:english_learning_player/features/library/library_dependencies.dart';
import 'package:english_learning_player/core/platform/folder_access_gateway_provider.dart';
import 'package:english_learning_player/core/platform/folder_access_gateway.dart';
import 'package:english_learning_player/features/library/folder_source_view_model.dart';
import 'package:english_learning_player/features/library/library_folder_view_model.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:english_learning_player/main_native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_library_folder_repository.dart';
import 'fakes/fake_folder_access_gateway.dart';

void main() {
  final material = LearningMaterial(
    id: 'test-material',
    ownerId: 'local-default',
    title: '合成教材',
    audioAssetId: 'test-asset',
    status: MaterialStatus.localReady,
    createdAt: DateTime.utc(2026),
  );

  testWidgets('empty repository displays the library empty state', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryFolderRepositoryProvider.overrideWith(
            (ref) async => FakeLibraryFolderRepository(),
          ),
          materialRepositoryProvider.overrideWith(
            (ref) async => _FakeMaterialRepository([]),
          ),
        ],
        child: const EnglishLearningPlayer(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('目前沒有教材'), findsOneWidget);
  });

  testWidgets('shell cloud destination shows today directly without network', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final date = taipeiCalendarDay(DateTime.now())
        .subtract(const Duration(hours: 8));
    final cloud = LearningMaterial(
      id: 'cloud-news',
      ownerId: 'local-default',
      title: 'Cloud news fixture',
      audioAssetId: 'cloud-news',
      status: MaterialStatus.cloudReady,
      createdAt: date,
      publishedAt: date,
      sourceChannelId: bbcNewsChannelId,
      sourceChannelName: 'BBC News',
      hasOfflineAudio: false,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryFolderRepositoryProvider.overrideWith(
            (ref) async => FakeLibraryFolderRepository(),
          ),
          materialRepositoryProvider.overrideWith(
            (ref) async => _FakeMaterialRepository([cloud]),
          ),
          playbackHistoryProvider.overrideWith((ref) async => []),
          firebaseSyncRuntimeProvider.overrideWith((ref) async => null),
        ],
        child: const EnglishLearningPlayer(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('雲端教材'));
    await tester.pumpAndSettle();
    expect(find.text('查詢可用教材'), findsNothing);
    expect(find.text('找到 1 部教材'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Cloud news fixture'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Cloud news fixture'), findsOneWidget);
    expect(find.text('修改條件'), findsNothing);
    await tester.tap(find.widgetWithText(NavigationDestination, '教材庫'));
    await tester.pumpAndSettle();
    expect(find.text('我的教材'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('local repository data reaches the library view', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryFolderRepositoryProvider.overrideWith(
            (ref) async => FakeLibraryFolderRepository(),
          ),
          materialRepositoryProvider.overrideWith(
            (ref) async => _FakeMaterialRepository([material]),
          ),
        ],
        child: const EnglishLearningPlayer(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('合成教材'), findsOneWidget);
  });

  testWidgets('library exposes add actions and filters its local materials', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryFolderRepositoryProvider.overrideWith(
            (ref) async => FakeLibraryFolderRepository(),
          ),
          materialRepositoryProvider.overrideWith(
            (ref) async => _FakeMaterialRepository([material]),
          ),
        ],
        child: const EnglishLearningPlayer(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('新增'));
    await tester.pumpAndSettle();
    expect(find.text('匯入媒體'), findsOneWidget);
    expect(find.text('匯入資料夾（僅 macOS）'), findsOneWidget);
    expect(find.text('從相簿匯入（尚未提供）'), findsOneWidget);

    await tester.tap(find.text('從相簿匯入（尚未提供）'));
    await tester.pumpAndSettle();
    expect(find.text('合成教材'), findsOneWidget);
    await tester.tap(find.text('匯入資料夾（僅 macOS）'));
    await tester.pumpAndSettle();
    expect(find.text('資料夾匯入目前僅支援 macOS；此平台可使用「匯入媒體」選取檔案。'), findsOneWidget);
    await tester.tap(find.byTooltip('搜尋'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pumpAndSettle();
    expect(find.text('目前沒有教材'), findsOneWidget);
  });

  testWidgets(
    'macOS folder import reports the selected source and inventory count',
    (tester) async {
      final gateway = FakeFolderAccessGateway([
        (
          relativePath: 'lesson.m4a',
          status: FolderEntryStatus.available,
          byteLength: 10,
          modifiedAt: null,
        ),
      ]);
      addTearDown(gateway.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryFolderRepositoryProvider.overrideWith(
              (ref) async => FakeLibraryFolderRepository(),
            ),
            materialRepositoryProvider.overrideWith(
              (ref) async => _FakeMaterialRepository([]),
            ),
            folderAccessGatewayProvider.overrideWithValue(gateway),
            reconcileFolderInventoryProvider.overrideWithValue(
              ignoreFolderImport,
            ),
          ],
          child: const EnglishLearningPlayer(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('新增'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('匯入資料夾'));
      await tester.pumpAndSettle();

      expect(find.text('已連結「Test source」，找到 1 個檔案。'), findsOneWidget);
      expect(gateway.scanCount, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('a read failure can be retried through the same repository', (
    tester,
  ) async {
    final repository = _FakeMaterialRepository([material])..fail = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryFolderRepositoryProvider.overrideWith(
            (ref) async => FakeLibraryFolderRepository(),
          ),
          materialRepositoryProvider.overrideWith((ref) async => repository),
        ],
        child: const EnglishLearningPlayer(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('合成教材'), findsNothing);
    final retry = find.text('無法讀取教材，重試');
    expect(retry, findsOneWidget);

    repository.fail = false;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(find.text('合成教材'), findsOneWidget);
  });
}

final class _FakeMaterialRepository implements MaterialRepository {
  _FakeMaterialRepository(this.materials);

  final List<LearningMaterial> materials;
  bool fail = false;

  @override
  Future<List<LearningMaterial>> listMaterials() async {
    if (fail) throw StateError('Simulated local read failure');
    return materials;
  }

  @override
  Future<void> saveDuration({
    required String materialId,
    required int durationMs,
  }) async {}

  @override
  Future<StoredAudioAsset?> audioAssetForMaterial(String materialId) async =>
      null;

  @override
  Future<InsertMaterialResult> insertAudio({
    required StoredAudioAsset asset,
    required String sourceKey,
    required String title,
    String? sourceFileName,
    required String materialId,
    required DateTime createdAt,
  }) =>
      throw UnsupportedError('Import is not exercised by these widget tests.');

  @override
  Future<SubtitleTrack> saveSubtitleTrack(
    SubtitleTrack track, {
    required bool manual,
  }) => throw UnsupportedError(
    'Subtitles are not exercised by these widget tests.',
  );

  @override
  Future<List<SubtitleTrack>> listSubtitleTracks(String materialId) async =>
      const [];
}
