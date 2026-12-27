import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../player_view_state.dart';
import '../subtitle_follow_controller.dart';

final class PlayerWorkspaceTabBar extends StatelessWidget {
  const PlayerWorkspaceTabBar({
    super.key,
    required this.desktop,
    required this.activeTab,
    required this.canStudy,
    required this.state,
    required this.followController,
    required this.onSelectTab,
    required this.onOpenSubtitleSettings,
  });

  final bool desktop;
  final int activeTab;
  final bool canStudy;
  final PlayerViewState state;
  final SubtitleFollowController followController;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenSubtitleSettings;

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    return Align(
      alignment: desktop ? Alignment.centerLeft : Alignment.center,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final slotWidth =
                (constraints.maxWidth -
                    (activeTab == 0 ? ReadingWorkspaceSpacing.touch * 2 : 0)) /
                3;
            final fits =
                slotWidth >=
                MediaQuery.textScalerOf(context).scale(52) +
                    EditorialSpacing.lg;
            return Wrap(
              alignment: WrapAlignment.center,
              spacing: 0,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final (index, label) in [
                  '逐句字幕',
                  '單字片語',
                  '文法解析',
                ].indexed)
                  SizedBox(
                    width: fits ? slotWidth : null,
                    child: Semantics(
                      selected: activeTab == index,
                      child: TextButton(
                        key: ValueKey('workspace-tab-$index'),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(
                            ReadingWorkspaceSpacing.touch,
                            ReadingWorkspaceSpacing.touch,
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: const EdgeInsets.symmetric(
                            horizontal: EditorialSpacing.sm,
                            vertical: ReadingWorkspaceSpacing.micro,
                          ),
                          textStyle: Theme.of(context).textTheme.labelMedium,
                          foregroundColor: activeTab == index
                              ? colors.primary
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        onPressed: index == 0 || canStudy
                            ? () => onSelectTab(index)
                            : null,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              label,
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                            const SizedBox(
                              height: ReadingWorkspaceSpacing.micro,
                            ),
                            Container(
                              width: 24,
                              height: 2,
                              color: activeTab == index
                                  ? colors.primary
                                  : Colors.transparent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (activeTab == 0)
                  ListenableBuilder(
                    listenable: followController,
                    builder: (context, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Semantics(
                          label: '字幕自動跟隨',
                          value:
                              followController.policy == FollowPolicy.disabled
                              ? '已關閉'
                              : followController.isFollowing
                              ? '跟隨中'
                              : '自由瀏覽',
                          toggled: followController.shouldAutoFollow,
                          child: IconButton(
                            key: const ValueKey('subtitleFollowControl'),
                            tooltip:
                                followController.policy == FollowPolicy.disabled
                                ? '自動跟隨已關閉，點擊定位目前字幕'
                                : followController.isFollowing
                                ? '字幕跟隨中，點擊自由瀏覽'
                                : '回到播放位置並恢復跟隨',
                            style: IconButton.styleFrom(
                              minimumSize: const Size(
                                ReadingWorkspaceSpacing.touch,
                                ReadingWorkspaceSpacing.touch,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: EdgeInsets.zero,
                              foregroundColor: followController.shouldAutoFollow
                                  ? colors.primary
                                  : Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                            ),
                            iconSize: 18,
                            onPressed: state.timeline == null
                                ? null
                                : () {
                                    if (followController.policy ==
                                        FollowPolicy.disabled) {
                                      followController.locateCurrentCue();
                                    } else if (followController.isFollowing) {
                                      followController.userStartedBrowsing();
                                    } else {
                                      followController.resumeFollowing();
                                    }
                                  },
                            icon: Icon(
                              followController.policy == FollowPolicy.disabled
                                  ? Icons.location_disabled_outlined
                                  : followController.isFollowing
                                  ? Icons.my_location_rounded
                                  : Icons.location_searching_rounded,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '字幕設定',
                          style: IconButton.styleFrom(
                            minimumSize: const Size(
                              ReadingWorkspaceSpacing.touch,
                              ReadingWorkspaceSpacing.touch,
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          iconSize: 18,
                          onPressed: state.isReady && !state.subtitlesPending
                              ? onOpenSubtitleSettings
                              : null,
                          icon: const Icon(Icons.closed_caption_outlined),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
