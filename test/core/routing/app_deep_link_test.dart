import 'package:english_learning_player/core/routing/app_deep_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses supported deep link paths and sanitizes ref', () {
    expect(AppDeepLink.parseRouteName('/').kind, AppDeepLinkKind.today);
    expect(AppDeepLink.parseRouteName('/today?ref=digest').refSource, 'digest');
    expect(AppDeepLink.parseRouteName('/review').kind, AppDeepLinkKind.review);
    expect(
      AppDeepLink.parseRouteName('/privacy').kind,
      AppDeepLinkKind.privacy,
    );
    expect(
      AppDeepLink.parseRouteName('/terms.html').kind,
      AppDeepLinkKind.terms,
    );

    final challenge = AppDeepLink.parseRouteName(
      '/challenge/orig_abc-123?ref=share_challenge',
    );
    expect(challenge.kind, AppDeepLinkKind.challenge);
    expect(challenge.materialId, 'orig_abc-123');
    expect(challenge.refSource, 'share_challenge');
    expect(challenge.hasMaterialTarget, isTrue);
    expect(
      challenge.canonicalUri().toString(),
      'https://english-learning-player-auth.web.app/challenge/orig_abc-123?ref=share_challenge',
    );
    expect(
      challenge.shareUri().toString(),
      'https://english-learning-player-auth.web.app/#/challenge/orig_abc-123?ref=share_challenge',
    );

    final shared = AppDeepLink.parseRouteName(
      '/s/challenge/orig_abc-123?ref=share_challenge',
    );
    expect(shared, challenge);
    expect(AppDeepLink.parse(challenge.shareUri()), challenge);

    final podcast = AppDeepLink.parseRouteName('/podcast/orig_1');
    expect(podcast.kind, AppDeepLinkKind.podcast);
    expect(
      podcast.canonicalUri().toString(),
      'https://english-learning-player-auth.web.app/podcast/orig_1',
    );

    final news = AppDeepLink.parseRouteName('/news/bbc_123');
    expect(news.kind, AppDeepLinkKind.news);
    expect(news.materialId, 'bbc_123');
  });

  test(
    'rejects unsafe material ids, unsafe ref values, and unknown routes',
    () {
      expect(
        AppDeepLink.parseRouteName('/podcast/../secret').kind,
        AppDeepLinkKind.today,
      );
      expect(
        AppDeepLink.parseRouteName('/challenge/bad!id').kind,
        AppDeepLinkKind.today,
      );
      expect(
        AppDeepLink.parseRouteName('/today?ref=<script>').refSource,
        isNull,
      );
      expect(
        AppDeepLink.parseRouteName('/unknown/path/extra').kind,
        AppDeepLinkKind.today,
      );
      expect(AppDeepLink.parseRouteName(null).kind, AppDeepLinkKind.today);
    },
  );
}
