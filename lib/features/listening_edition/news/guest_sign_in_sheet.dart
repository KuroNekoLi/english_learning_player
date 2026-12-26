import 'package:material_ui/material_ui.dart';

import '../edition_widgets.dart';

Future<void> showGuestSignInSheet(
  BuildContext context, {
  required VoidCallback onSignIn,
  String? headline,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheetContext) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Overline('ELP　 /　 FREE EARLY ACCESS'),
            const SizedBox(height: 10),
            Text(
              headline ?? '登入解鎖每日完整新聞與跨裝置複習',
              style: sheetContext.serif(26, height: 1.2),
            ),
            const SizedBox(height: 14),
            for (final (icon, text) in const [
              (Icons.newspaper_outlined, '每天 5 分鐘真實雙語新聞與重點導讀'),
              (Icons.bookmarks_outlined, '自動保留你剛收藏的片語與複習進度'),
              (Icons.devices_rounded, '早鳥期間全功能免費，手機與電腦同步'),
            ])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Icon(icon, size: 20, color: sheetContext.ink.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        text,
                        style: sheetContext.meta.copyWith(
                          color: sheetContext.ink.textPrimary,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 20),
            ActionButton(
              '前往一鍵登入',
              Icons.login_rounded,
              () {
                Navigator.of(sheetContext).pop();
                onSignIn();
              },
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () => Navigator.of(sheetContext).pop(),
              child: const Text('先繼續試聽原創 Podcast'),
            ),
          ],
        ),
      ),
    ),
  ),
);
