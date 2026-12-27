/// Pure Dart deep-link parser & canonical URL builder for ELP across Web,
/// iOS Universal Links, Android App Links, and macOS.
enum AppDeepLinkKind { today, review, podcast, challenge, news, privacy, terms }

final class AppDeepLink {
  const AppDeepLink({required this.kind, this.materialId, this.refSource});

  static const canonicalHost = 'english-learning-player-auth.web.app';
  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static final _refPattern = RegExp(r'^[A-Za-z0-9_-]{1,48}$');

  final AppDeepLinkKind kind;
  final String? materialId;
  final String? refSource;

  /// Parses an incoming URL or route URI, falling back safely to [AppDeepLinkKind.today].
  static AppDeepLink parse(Uri uri) {
    if (uri.path == '/' && uri.fragment.startsWith('/')) {
      final route = Uri.tryParse(uri.fragment);
      if (route != null && !route.hasAuthority && !route.hasFragment) {
        uri = route;
      }
    }
    final rawSegments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final segments =
        rawSegments.length >= 2 && rawSegments.first.toLowerCase() == 's'
        ? rawSegments.sublist(1)
        : rawSegments;
    final refRaw = uri.queryParameters['ref'];
    final refSource = refRaw != null && _refPattern.hasMatch(refRaw)
        ? refRaw
        : null;

    if (segments.isEmpty) {
      return AppDeepLink(kind: AppDeepLinkKind.today, refSource: refSource);
    }
    final head = segments.first.toLowerCase();
    if (segments.length == 1) {
      return switch (head) {
        'today' => AppDeepLink(
          kind: AppDeepLinkKind.today,
          refSource: refSource,
        ),
        'review' => AppDeepLink(
          kind: AppDeepLinkKind.review,
          refSource: refSource,
        ),
        'privacy' || 'privacy.html' => AppDeepLink(
          kind: AppDeepLinkKind.privacy,
          refSource: refSource,
        ),
        'terms' || 'terms.html' => AppDeepLink(
          kind: AppDeepLinkKind.terms,
          refSource: refSource,
        ),
        _ => AppDeepLink(kind: AppDeepLinkKind.today, refSource: refSource),
      };
    }
    if (segments.length == 2 && _idPattern.hasMatch(segments[1])) {
      final id = segments[1];
      return switch (head) {
        'podcast' => AppDeepLink(
          kind: AppDeepLinkKind.podcast,
          materialId: id,
          refSource: refSource,
        ),
        'challenge' => AppDeepLink(
          kind: AppDeepLinkKind.challenge,
          materialId: id,
          refSource: refSource,
        ),
        'news' => AppDeepLink(
          kind: AppDeepLinkKind.news,
          materialId: id,
          refSource: refSource,
        ),
        _ => AppDeepLink(kind: AppDeepLinkKind.today, refSource: refSource),
      };
    }
    return AppDeepLink(kind: AppDeepLinkKind.today, refSource: refSource);
  }

  /// Parses Flutter's [RouteSettings.name] safely without throwing.
  static AppDeepLink parseRouteName(String? routeName) {
    if (routeName == null || routeName.trim().isEmpty) {
      return const AppDeepLink(kind: AppDeepLinkKind.today);
    }
    final parsed = Uri.tryParse(routeName.trim());
    if (parsed == null) return const AppDeepLink(kind: AppDeepLinkKind.today);
    return parse(parsed);
  }

  /// Whether this link targets a specific material route.
  bool get hasMaterialTarget =>
      materialId != null &&
      (kind == AppDeepLinkKind.podcast ||
          kind == AppDeepLinkKind.challenge ||
          kind == AppDeepLinkKind.news);

  /// Stable key for one-shot consumption inside widgets.
  String get identityKey =>
      '${kind.name}:${materialId ?? ''}:${refSource ?? ''}';

  /// Canonical HTTPS URL for sharing, SEO, and Universal/App Links.
  Uri canonicalUri({String host = canonicalHost}) {
    final segments = switch (kind) {
      AppDeepLinkKind.today => const ['today'],
      AppDeepLinkKind.review => const ['review'],
      AppDeepLinkKind.privacy => const ['privacy'],
      AppDeepLinkKind.terms => const ['terms'],
      AppDeepLinkKind.podcast => ['podcast', ?materialId],
      AppDeepLinkKind.challenge => ['challenge', ?materialId],
      AppDeepLinkKind.news => ['news', ?materialId],
    };
    return Uri(
      scheme: 'https',
      host: host,
      pathSegments: segments,
      queryParameters: refSource == null ? null : {'ref': refSource!},
    );
  }

  /// Flutter Web uses fragment routing. A bare path opens the home page
  /// on the hosted app, even when Hosting rewrites it to index.html.
  Uri shareUri({String host = canonicalHost}) {
    final route = canonicalUri(host: host);
    return Uri.https(host, '/').replace(
      fragment: route.hasQuery ? '${route.path}?${route.query}' : route.path,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppDeepLink &&
      other.kind == kind &&
      other.materialId == materialId &&
      other.refSource == refSource;

  @override
  int get hashCode => Object.hash(kind, materialId, refSource);

  @override
  String toString() => 'AppDeepLink($identityKey)';
}
