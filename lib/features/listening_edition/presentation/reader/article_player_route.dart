import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/account/account_scope_providers.dart';
import '../../../library/library_view_model.dart';
import '../../../library/domain/material_repository.dart';
import '../../../player/player_page.dart';
import '../../../player/player_view_model.dart';
import '../../../sync/firebase_sync_dependencies.dart';
import '../../domain/news_catalog.dart';
import '../widgets/news_widgets.dart';
import 'reader_page.dart';
import '../../data/preview_recording_loader.dart';
import '../../domain/daily_catalog.dart';
import '../../data/shared_newsroom_client.dart';
import '../../data/shared_original_loader.dart';

String readingLabel(Article article) =>
    article.playable || article.source != null ? '開始聽讀' : '雙語稿';

Future<void> openArticlePlayer(
  BuildContext context,
  WidgetRef ref,
  Article article, {
  int? index,
  LearningMaterial? material,
  bool replaceRoute = false,
  bool autoplay = false,
}) async {
  Future<void> navigate(Widget page, {String? routeName}) {
    if (replaceRoute) {
      return Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          settings: routeName == null ? null : RouteSettings(name: routeName),
          builder: (_) => page,
        ),
      );
    }
    return pushNews(context, ref, page, routeName: routeName);
  }

  void advanceQueue(BuildContext ctx, WidgetRef r, DailyEntry next) {
    final nextArticle = next.article;
    if (nextArticle == null) return;
    openArticlePlayer(
      ctx,
      r,
      nextArticle,
      material: next.material,
      replaceRoute: true,
      autoplay: true,
    );
  }

  final scope = ref.read(accountScopeProvider);
  if (ref.read(localResetGateProvider)) return;

  final issue = article.issue;
  final source = article.source;
  final id = source?.materialId ?? issue?.materialId;
  bool matches(LearningMaterial item) =>
      item.id == id &&
      item.ownerId == scope.ownerId &&
      (source != null
          ? item.hasOfflineAudio
          : item.isPlatform && item.audioSha256 == issue?.audioSha256);
  final item = material != null && matches(material)
      ? material
      : ref
            .read(libraryViewModelProvider)
            .asData
            ?.value
            .where(matches)
            .firstOrNull;
  final validIndex =
      index != null && index >= 0 && index < article.starts.length
      ? index
      : null;
  if (item != null && (item.hasOfflineAudio || source != null)) {
    await navigate(
      ReaderPage(
        article,
        index: validIndex,
        material: item,
        autoplay: autoplay,
        onAdvanceQueue: advanceQueue,
      ),
      routeName: '/player/${item.id}',
    );
    return;
  }

  if (source != null) {
    _message(context, '找不到本機音訊，請回教材庫確認下載狀態。');
    return;
  }

  if (issue != null && article.story.cloudMaterialId == issue.materialId) {
    final loader = ref.read(sharedOriginalLoaderProvider)(issue);
    if (loader == null) {
      final showcase = ref.read(publicShowcaseClientProvider);
      if (showcase != null && article.podcast) {
        final preview = _material(article, issue, scope.ownerId);
        await navigate(
          ReaderPage(
            article,
            index: validIndex,
            material: preview,
            playbackLoader: PublicShowcasePlaybackLoader(showcase, article),
            preview: true,
            autoplay: autoplay,
            onAdvanceQueue: advanceQueue,
          ),
          routeName: '/player/${preview.id}',
        );
        return;
      }
      _message(context, '請登入 ELP 後開啟共用教材。');
      return;
    }
    final sync = item == null
        ? null
        : ref.read(firebaseSyncRuntimeProvider).asData?.value;
    final canUseSyncedPlayer =
        sync != null && await sync.consent.isCloudSyncEnabled(scope.cloudUid);
    if (!context.mounted ||
        !identical(ref.read(accountScopeProvider), scope) ||
        ref.read(localResetGateProvider)) {
      return;
    }
    await navigate(
      ReaderPage(
        article,
        index: validIndex,
        material: item ?? _material(article, issue, scope.ownerId),
        playbackLoader: canUseSyncedPlayer ? null : loader,
        autoplay: autoplay,
        onAdvanceQueue: advanceQueue,
      ),
      routeName: '/player/${issue.materialId}',
    );
    return;
  }

  if (item != null) {
    await navigate(
      ReaderPage(
        article,
        index: validIndex,
        material: item,
        autoplay: autoplay,
        onAdvanceQueue: advanceQueue,
      ),
      routeName: '/player/${item.id}',
    );
    return;
  }
  if (article.previewRecording != null) {
    final preview = LearningMaterial(
      id: 'newsroom-preview-${article.id}-${article.story.revision}',
      ownerId: scope.ownerId,
      title: article.story.title,
      audioAssetId: 'preview-${article.id}',
      status: MaterialStatus.localReady,
      createdAt: issue?.issuedAt ?? DateTime.now().toUtc(),
      hasOfflineAudio: false,
    );
    await navigate(
      ReaderPage(
        article,
        index: validIndex,
        material: preview,
        playbackLoader: PreviewRecordingLoader(article),
        preview: true,
        autoplay: autoplay,
        onAdvanceQueue: advanceQueue,
      ),
      routeName: '/player/${preview.id}',
    );
    if (context.mounted &&
        ref.read(playerViewModelProvider).material?.id == preview.id &&
        identical(ref.read(accountScopeProvider), scope)) {
      await ref.read(playerViewModelProvider.notifier).closeForPractice();
    }
    return;
  }
  await navigate(ReaderPage(article, index: validIndex));
}

Future<void> pushPlayer(BuildContext context, WidgetRef ref, PlayerPage page) =>
    pushNews(context, ref, page, routeName: '/player/${page.material.id}');

void _message(BuildContext context, String message) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));

LearningMaterial _material(Article article, IssueInfo issue, String ownerId) =>
    LearningMaterial(
      id: issue.materialId,
      ownerId: ownerId,
      title: article.story.title,
      audioAssetId: issue.materialId,
      status: MaterialStatus.cloudReady,
      createdAt: issue.issuedAt ?? DateTime.now().toUtc(),
      publishedAt: issue.issuedAt,
      audioSha256: issue.audioSha256,
      hasOfflineAudio: false,
      isPlatform: true,
    );

Future<Uri> previewUri(WidgetRef ref, Article article) async {
  if (article.previewRecording != null) return article.previewRecording!;
  final issue = article.issue!;
  final owner = ref.read(accountScopeProvider).ownerId;
  final loader = ref.read(sharedOriginalLoaderProvider)(issue);
  if (loader == null) {
    final showcase = ref.read(publicShowcaseClientProvider);
    if (showcase == null || ref.read(localResetGateProvider)) {
      throw StateError('Shared audio unavailable');
    }
    return showcase.audio(issue.materialId, issue.editionId);
  }
  if (ref.read(localResetGateProvider)) {
    throw StateError('Shared audio unavailable');
  }
  final bundle = await loader.load(_material(article, issue, owner));
  return bundle.source.uri;
}
