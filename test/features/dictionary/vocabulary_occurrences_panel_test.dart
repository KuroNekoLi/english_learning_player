import 'package:english_learning_player/core/content/content_ref.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/features/dictionary/domain/word_occurrence.dart';
import 'package:english_learning_player/features/dictionary/services/vocabulary_query_providers.dart';
import 'package:english_learning_player/features/dictionary/widgets/vocabulary_occurrences_panel.dart';
import 'package:english_learning_player/features/dictionary/widgets/vocabulary_audio_button.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'detail queries bounded scopes, lazy sentence and explicit next page',
    (tester) async {
      final requests = <VocabularyQueryKey>[];
      var segmentReads = 0;
      final audioRequests = <VocabularySegmentKey>[];
      final container = ProviderContainer(
        overrides: [
          accountScopeProvider.overrideWithValue(AccountScope('alice')),
          vocabularyVNextEnabledProvider.overrideWithValue(true),
          vocabularyRemoteProvider.overrideWith((ref) async => null),
          vocabularyAudioActionsProvider.overrideWithValue((
            play: (request, owner, alive, started) async {
              audioRequests.add(request);
              started();
              return true;
            },
            stop: (_) async {},
          )),
          vocabularyPageProvider.overrideWith((ref, key) async {
            requests.add(key);
            final content = key.scope == ContentScope.platform
                ? ContentRef.platform(materialId: 'shared', releaseId: 'r1')
                : ContentRef.private(
                    ownerId: 'alice',
                    materialId: 'private',
                    releaseId: 'r1',
                  );
            return (
              entries: [
                (
                  title: key.scope == ContentScope.platform
                      ? 'Shared fixture'
                      : 'Private fixture',
                  occurrence: WordOccurrence(
                    lemma: key.word,
                    content: content,
                    transcriptSha256: 'a' * 64,
                    segmentId: 'cue-1',
                    startMs: 1000,
                    endMs: 2000,
                  ),
                ),
              ],
              nextCursor: key.cursor == null
                  ? 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-0001'
                  : null,
            );
          }),
          vocabularySegmentProvider.overrideWith((ref, key) async {
            segmentReads++;
            return (
              english: 'Verified sentence.',
              translations: ['Translation fixture'],
            );
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: VocabularyOccurrencesPanel(word: 'inflation'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(requests.length, 2);
      expect(requests.map((r) => r.scope).toSet(), ContentScope.values.toSet());
      expect(segmentReads, 0);
      expect(find.text('Shared fixture'), findsOneWidget);
      expect(find.text('Private fixture'), findsOneWidget);
      await tester.tap(find.text('Shared fixture'));
      await tester.pumpAndSettle();
      expect(segmentReads, 1);
      expect(find.text('Verified sentence.'), findsOneWidget);
      expect(audioRequests, isEmpty);
      await tester.tap(find.text('播放原音'));
      await tester.pumpAndSettle();
      expect(
        audioRequests.single.occurrence.content.scope,
        ContentScope.platform,
      );
      await tester.tap(find.widgetWithText(ChoiceChip, '我的教材'));
      await tester.pumpAndSettle();
      expect(find.text('Shared fixture'), findsNothing);
      expect(find.text('Private fixture'), findsOneWidget);
      await tester.tap(find.text('下一頁'));
      await tester.pumpAndSettle();
      expect(requests.last.scope, ContentScope.private);
      expect(requests.last.cursor, isNotNull);
      expect(segmentReads, 1);
    },
  );
  testWidgets('feature gate disabled means zero query requests', (
    tester,
  ) async {
    var reads = 0;
    final container = ProviderContainer(
      overrides: [
        vocabularyVNextEnabledProvider.overrideWithValue(false),
        vocabularyPageProvider.overrideWith((ref, key) async {
          reads++;
          return null;
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: VocabularyOccurrencesPanel(word: 'inflation')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(reads, 0);
  });
}
