import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_components.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../../learning/domain/learning_session.dart';
import '../../library/domain/material_repository.dart';
import '../player_view_state.dart';

String formatPlayerDisplayTitle(String title) => title
    .replaceFirst(RegExp(r'\.(m4a|mp3|wav|mp4)$', caseSensitive: false), '')
    .replaceFirst(RegExp(r'\s*\[[A-Za-z0-9_-]{11}\]$'), '')
    .replaceAll('_', ' ')
    .trim();

final class PlayerHeaderBar extends StatelessWidget
    implements PreferredSizeWidget {
  const PlayerHeaderBar({
    super.key,
    required this.material,
    required this.state,
    required this.isOwner,
    required this.canStudy,
    required this.activeTab,
    required this.immersive,
    required this.focusedReading,
    required this.splitWorkspace,
    required this.onToggleFocusedReading,
    required this.onToggleSplitWorkspace,
    required this.onExitImmersive,
    required this.onSelectVisibility,
    required this.onMenuSelected,
  });

  final LearningMaterial material;
  final PlayerViewState state;
  final bool isOwner;
  final bool canStudy;
  final int activeTab;
  final bool immersive;
  final bool focusedReading;
  final bool splitWorkspace;
  final VoidCallback onToggleFocusedReading;
  final VoidCallback onToggleSplitWorkspace;
  final VoidCallback onExitImmersive;
  final ValueChanged<SubtitleVisibility> onSelectVisibility;
  final ValueChanged<String> onMenuSelected;

  @override
  Size get preferredSize =>
      const Size.fromHeight(ReadingWorkspaceSpacing.headerHeight);

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return AppBar(
      leading: Navigator.of(context).canPop()
          ? IconButton(
              tooltip: '收合播放器',
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.keyboard_arrow_down),
            )
          : null,
      toolbarHeight: ReadingWorkspaceSpacing.headerHeight,
      titleSpacing: EditorialSpacing.xs,
      actions: [
        if (width >= EditorialSize.expanded && !immersive) ...[
          IconButton(
            tooltip: focusedReading ? '寬版閱讀' : '專注閱讀',
            onPressed: onToggleFocusedReading,
            icon: Icon(
              focusedReading ? Icons.fullscreen : Icons.fullscreen_exit,
            ),
          ),
          if (width >= EditorialSize.readerMax && canStudy)
            IconButton(
              tooltip: splitWorkspace && activeTab == 0 ? '單欄學習' : '雙欄學習',
              onPressed: onToggleSplitWorkspace,
              icon: Icon(
                splitWorkspace && activeTab == 0
                    ? Icons.view_agenda_outlined
                    : Icons.view_week_outlined,
              ),
            ),
        ],
        if (immersive)
          IconButton(
            tooltip: '退出沉浸閱讀',
            onPressed: onExitImmersive,
            icon: const Icon(Icons.fullscreen_exit_rounded),
          ),
        if (activeTab == 0 || !canStudy)
          PopupMenuButton<SubtitleVisibility>(
            key: const ValueKey('subtitleLanguageMenu'),
            tooltip: '字幕語言',
            enabled:
                state.timeline != null &&
                state.learning?.mode != LearningMode.intensive,
            initialValue: state.normalVisibility,
            onSelected: onSelectVisibility,
            itemBuilder: (_) => [
              for (final option in const [
                (SubtitleVisibility.englishOnly, '英文'),
                (SubtitleVisibility.chineseOnly, '中文'),
                (SubtitleVisibility.bilingual, '雙語'),
                (SubtitleVisibility.hidden, '隱藏'),
              ])
                CheckedPopupMenuItem(
                  value: option.$1,
                  checked: state.normalVisibility == option.$1,
                  child: Text(option.$2),
                ),
            ],
            child: Tooltip(
              message: '字幕語言',
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: ReadingWorkspaceSpacing.touch,
                  minWidth: ReadingWorkspaceSpacing.touch,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(switch (state.normalVisibility) {
                      SubtitleVisibility.englishOnly => '英文',
                      SubtitleVisibility.chineseOnly => '中文',
                      SubtitleVisibility.bilingual => '雙語',
                      SubtitleVisibility.hidden => '隱藏',
                    }, style: Theme.of(context).textTheme.labelMedium),
                    const Icon(Icons.expand_more, size: 16),
                  ],
                ),
              ),
            ),
          ),
        if (isOwner)
          PopupMenuButton<String>(
            tooltip: '更多選項',
            enabled: state.isReady,
            onSelected: onMenuSelected,
            itemBuilder: (_) => [
              if (kDebugMode)
                const PopupMenuItem(
                  value: 'playbackDiagnostics',
                  child: Text('複製播放診斷紀錄（Debug）'),
                ),
              if (activeTab == 0)
                PopupMenuItem(
                  value: 'immersive',
                  child: Text(immersive ? '退出沉浸閱讀' : '沉浸閱讀'),
                ),
              if (immersive)
                const PopupMenuItem(value: 'subtitles', child: Text('字幕設定')),
              const PopupMenuItem(value: 'style', child: Text('閱讀樣式')),
              if (canStudy)
                const PopupMenuItem(value: 'study', child: Text('完整教材（專注研讀）')),
            ],
          ),
      ],
      title: Tooltip(
        message: material.title,
        excludeFromSemantics: true,
        child: EditorialMasthead(
          material.sourceChannelName?.toUpperCase() ?? 'LISTEN',
          formatPlayerDisplayTitle(material.title),
        ),
      ),
    );
  }
}
