import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/analytics/analytics_service.dart';
import '../../../../core/routing/app_deep_link.dart';
import 'edition_widgets.dart';
import '../../domain/news_catalog.dart';
import '../../data/share_card_export_stub.dart'
    if (dart.library.js_interop) '../../data/share_card_export_web.dart'
    as exporter;

/// Builds the canonical share URL for an article, strictly keeping public
/// challenge/podcast links reserved for verified 100% original synthetic podcasts.
Uri buildArticleShareUri(Article article, {bool challenge = false}) {
  final materialId = article.issue?.materialId;
  final isOriginal =
      article.podcast && (article.issue?.analysis?.isSynthetic ?? false);
  if (materialId != null && materialId.isNotEmpty) {
    if (isOriginal) {
      return AppDeepLink(
        kind: challenge ? AppDeepLinkKind.challenge : AppDeepLinkKind.podcast,
        materialId: materialId,
        refSource: challenge ? 'share_challenge' : 'share_podcast',
      ).shareUri();
    }
    return AppDeepLink(
      kind: AppDeepLinkKind.news,
      materialId: materialId,
      refSource: 'share_news',
    ).shareUri();
  }
  return const AppDeepLink(
    kind: AppDeepLinkKind.today,
    refSource: 'share',
  ).canonicalUri();
}

/// Builds a concise, zero-clutter share caption for LINE, Threads, or Instagram.
String buildShareCaption({
  required String title,
  required List<String> highlights,
  required Uri url,
  bool isPublicOriginal = false,
}) {
  final lines = <String>[
    isPublicOriginal ? '聽一句英文，猜猜他們在說什麼？　$title' : '今天一起聽新聞　$title',
    for (final item in highlights.take(isPublicOriginal ? 1 : 3))
      if (item.trim().isNotEmpty)
        '• ${isPublicOriginal ? item.split(' — ').first : item.trim()}',
    isPublicOriginal ? '免登入點開就能直接聽：$url' : '登入免費聽完整雙語報導：$url',
  ];
  return lines.join('\n');
}

/// Opens the Editorial share sheet with canonical link copy, caption copy,
/// and PNG study-card rendering.
Future<void> showShareCardSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required List<String> highlights,
  required Uri shareUrl,
  bool isPublicOriginal = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _ShareCardSheet(
      title: title,
      subtitle: subtitle,
      highlights: highlights.take(3).toList(),
      shareUrl: shareUrl,
      isPublicOriginal: isPublicOriginal,
    ),
  );
}

class _ShareCardSheet extends ConsumerStatefulWidget {
  const _ShareCardSheet({
    required this.title,
    required this.subtitle,
    required this.highlights,
    required this.shareUrl,
    required this.isPublicOriginal,
  });

  final String title;
  final String subtitle;
  final List<String> highlights;
  final Uri shareUrl;
  final bool isPublicOriginal;

  @override
  ConsumerState<_ShareCardSheet> createState() => _ShareCardSheetState();
}

class _ShareCardSheetState extends ConsumerState<_ShareCardSheet> {
  final _boundaryKey = GlobalKey();
  bool _exporting = false;

  Future<void> _copy(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    ref.read(analyticsServiceProvider).record(AnalyticsEvent.shareLinkCopied);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _exportPng() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final boundary =
          _boundaryKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final bytes = data?.buffer.asUint8List();
      if (bytes == null || !mounted) return;
      final saved = await exporter.saveStudyCardPng(
        bytes,
        'elp-study-card.png',
      );
      if (!mounted) return;
      final kb = (bytes.length / 1024).ceil();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved
                ? '已匯出學習圖卡（elp-study-card.png · ${kb}KB）'
                : '已產生學習圖卡（${kb}KB，請截圖或於瀏覽器下載）',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final caption = buildShareCaption(
      title: widget.title,
      highlights: widget.highlights,
      url: widget.shareUrl,
      isPublicOriginal: widget.isPublicOriginal,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(child: Overline('SHARE　 /　 分享挑戰與學習卡')),
                IconButton(
                  tooltip: '關閉',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            RepaintBoundary(
              key: _boundaryKey,
              child: _EditorialStudyCard(
                title: widget.title,
                subtitle: widget.subtitle,
                highlights: widget.highlights,
                isPublicOriginal: widget.isPublicOriginal,
              ),
            ),
            const SizedBox(height: 16),
            SelectableText(
              widget.shareUrl.toString(),
              style: context.meta.copyWith(fontSize: 13),
              maxLines: 2,
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                ActionButton(
                  '複製挑戰連結',
                  Icons.link_rounded,
                  () => _copy(widget.shareUrl.toString(), '已複製分享連結'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _copy(caption, '已複製分享文案'),
                  icon: const Icon(Icons.notes_rounded, size: 18),
                  label: const Text('複製分享文案'),
                ),
                OutlinedButton.icon(
                  onPressed: _exporting ? null : _exportPng,
                  icon: const Icon(Icons.image_outlined, size: 18),
                  label: Text(_exporting ? '產生中…' : '匯出 PNG 圖卡'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _EditorialStudyCard extends StatelessWidget {
  const _EditorialStudyCard({
    required this.title,
    required this.subtitle,
    required this.highlights,
    required this.isPublicOriginal,
  });

  final String title;
  final String subtitle;
  final List<String> highlights;
  final bool isPublicOriginal;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: const Color(0xFFFAF8F4),
        border: Border.all(color: const Color(0xFFD8D2C6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(width: 36, height: 3, color: const Color(0xFFB84A2E)),
          const SizedBox(height: 12),
          const Text(
            'ELP 英文日報  ·  5 分鐘通勤',
            style: TextStyle(
              fontSize: 11,
              letterSpacing: 1.4,
              fontWeight: FontWeight.w600,
              color: Color(0xFFB84A2E),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            title,
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              height: 1.25,
              color: Color(0xFF1A1A1A),
            ),
          ),
          if (subtitle.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              subtitle,
              style: const TextStyle(fontSize: 13, color: Color(0xFF5A554E)),
            ),
          ],
          if (highlights.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Divider(height: 1, color: Color(0xFFD8D2C6)),
            const SizedBox(height: 12),
            for (final line in highlights.take(isPublicOriginal ? 1 : 3))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  isPublicOriginal
                      ? '聽聽看，${line.split(' — ').first} 在這裡是什麼意思？'
                      : '• $line',
                  style: const TextStyle(
                    fontSize: 14,
                    height: 1.45,
                    color: Color(0xFF2B2824),
                  ),
                ),
              ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              const Text(
                'ELP Newsroom',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF5A554E),
                ),
              ),
              const Spacer(),
              if (isPublicOriginal)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    border: Border.all(color: const Color(0xFFB84A2E)),
                  ),
                  child: const Text(
                    '免登入即可盲聽',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFB84A2E),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
