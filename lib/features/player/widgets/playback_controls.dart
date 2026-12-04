import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';

import '../../learning/domain/learning_session.dart';
import '../player_view_model.dart';
import 'playback_time_label.dart';

final class PlaybackControls extends StatefulWidget {
  const PlaybackControls({
    super.key,
    required this.state,
    required this.viewModel,
    this.onRetryAudio,
    this.onExplicitSeek,
  });

  final PlayerViewState state;
  final PlayerViewModel viewModel;
  final VoidCallback? onRetryAudio;
  final VoidCallback? onExplicitSeek;

  @override
  State<PlaybackControls> createState() => _PlaybackControlsState();
}

final class _PlaybackControlsState extends State<PlaybackControls> {
  double? _dragPosition;

  String _modeLabel(CuePlaybackMode mode) => switch (mode) {
    CuePlaybackMode.continuous => '連續播放',
    CuePlaybackMode.pauseAfterCue => '逐句暫停',
    CuePlaybackMode.repeatCue => '單句循環',
  };

  IconData _modeIcon(CuePlaybackMode mode) => switch (mode) {
    CuePlaybackMode.continuous => Icons.playlist_play_rounded,
    CuePlaybackMode.pauseAfterCue => Icons.pause_circle_outline_rounded,
    CuePlaybackMode.repeatCue => Icons.repeat_one_rounded,
  };

  Future<void> _showOptions(
    BuildContext context,
    PlayerViewState state,
    PlayerViewModel viewModel,
  ) async {
    final learning = state.learning;
    final intensive = learning?.mode == LearningMode.intensive;
    final mode = learning?.playbackMode ?? CuePlaybackMode.continuous;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            EditorialSpacing.lg,
            0,
            EditorialSpacing.lg,
            EditorialSpacing.lg,
          ),
          child: Column(
            key: const ValueKey('playbackOptionsSheet'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('播放設定', style: Theme.of(sheetContext).textTheme.titleLarge),
              const SizedBox(height: EditorialSpacing.sm),
              Text('播放模式', style: Theme.of(sheetContext).textTheme.labelLarge),
              for (final option in CuePlaybackMode.values)
                ListTile(
                  leading: Icon(_modeIcon(option)),
                  title: Text(_modeLabel(option)),
                  trailing: option == mode ? const Icon(Icons.check) : null,
                  selected: option == mode,
                  enabled:
                      learning != null &&
                      (option != CuePlaybackMode.repeatCue ||
                          learning.currentCue != null),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(viewModel.setCuePlaybackMode(option));
                  },
                ),
              const Divider(),
              ListTile(
                leading: Icon(intensive ? Icons.school : Icons.school_outlined),
                title: Text(intensive ? '退出精聽' : '精聽'),
                enabled: learning != null,
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  viewModel.toggleIntensiveMode();
                },
              ),
              TextButton(
                onPressed: () => Navigator.of(sheetContext).pop(),
                child: const Text('關閉播放設定'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final viewModel = widget.viewModel;
    final playback = state.playback;
    final duration = playback?.durationMs ?? state.material?.durationMs;
    final position = _dragPosition?.round() ?? playback?.positionMs ?? 0;
    final canSeek = state.isReady && duration != null && duration > 0;
    final buffered = playback?.bufferedMs;
    final bufferedTrackValue = canSeek && buffered != null
        ? buffered.toDouble().clamp(0.0, duration.toDouble())
        : null;
    final learning = state.learning;
    final mode = learning?.playbackMode ?? CuePlaybackMode.continuous;
    final intensive = learning?.mode == LearningMode.intensive;
    final theme = Theme.of(context);
    final editorial = EditorialColors.of(context);
    const playSize = ReadingWorkspaceSpacing.touch;
    final controlStyle = IconButton.styleFrom(
      minimumSize: const Size(playSize, playSize),
      maximumSize: const Size(playSize, playSize),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: EdgeInsets.zero,
    );
    final timeStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 12,
      fontWeight: FontWeight.w400,
      color: theme.colorScheme.onSurfaceVariant,
    );
    final speedControl = PopupMenuButton<double>(
      tooltip: '播放速度',
      enabled: state.isReady,
      initialValue: playback?.speed ?? 1,
      onSelected: (speed) => unawaited(viewModel.setSpeed(speed)),
      itemBuilder: (context) => [
        for (final speed in [0.5, 0.75, 0.9, 1.0, 1.25, 1.5, 2.0])
          PopupMenuItem(value: speed, child: Text('$speed×')),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ReadingWorkspaceSpacing.touch,
          minWidth: ReadingWorkspaceSpacing.touch,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${(playback?.speed ?? 1.0).toString().replaceFirst(RegExp(r'\.0$'), '')}×',
                style: timeStyle,
              ),
              const Icon(Icons.expand_more, size: 16),
            ],
          ),
        ),
      ),
    );
    final primaryControls = SizedBox(
      width: 232,
      child: Row(
        children: [
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: '上一句 (A / ←)',
                  style: controlStyle,
                  onPressed: !state.isReady || state.englishTrack == null
                      ? null
                      : () => unawaited(() async {
                          await viewModel.previousCue();
                          widget.onExplicitSeek?.call();
                        }()),
                  icon: const Icon(Icons.skip_previous_rounded),
                ),
                IconButton(
                  tooltip: '重播本句 (S)',
                  style: controlStyle,
                  onPressed: learning?.currentCue == null
                      ? null
                      : () => unawaited(() async {
                          await viewModel.replay();
                          widget.onExplicitSeek?.call();
                        }()),
                  icon: const Icon(Icons.replay_rounded),
                ),
              ],
            ),
          ),
          IconButton.filled(
            key: const ValueKey('primaryPlayPauseButton'),
            tooltip: state.isLoading || state.status == PlayerLoadStatus.idle
                ? '音訊準備中'
                : state.status == PlayerLoadStatus.error
                ? '重試音訊'
                : playback?.playing == true
                ? '暫停 (Space)'
                : '播放 (Space)',
            style: IconButton.styleFrom(
              fixedSize: const Size(playSize, playSize),
              minimumSize: const Size(playSize, playSize),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: EdgeInsets.zero,
              backgroundColor: editorial.primary,
              foregroundColor: editorial.onPrimary,
              disabledBackgroundColor: editorial.controlOutline.withValues(
                alpha: .22,
              ),
              disabledForegroundColor: editorial.textSecondary,
            ),
            onPressed: state.isReady
                ? () => unawaited(viewModel.togglePlayback())
                : state.status == PlayerLoadStatus.error
                ? widget.onRetryAudio
                : null,
            icon: state.isLoading || state.status == PlayerLoadStatus.idle
                ? SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: editorial.textSecondary,
                      semanticsLabel: '音訊準備中',
                    ),
                  )
                : Icon(
                    state.status == PlayerLoadStatus.error
                        ? Icons.refresh
                        : playback?.playing == true
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    color:
                        state.isReady ||
                            (state.status == PlayerLoadStatus.error &&
                                widget.onRetryAudio != null)
                        ? editorial.onPrimary
                        : editorial.textSecondary,
                    size: 24,
                  ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: '下一句 (D / →)',
                    style: controlStyle,
                    onPressed: !state.isReady || state.englishTrack == null
                        ? null
                        : () => unawaited(() async {
                            await viewModel.nextCue();
                            widget.onExplicitSeek?.call();
                          }()),
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                  IconButton(
                    key: const ValueKey('playbackOptionsButton'),
                    tooltip: '進階播放控制',
                    style: controlStyle,
                    onPressed: state.isReady
                        ? () => _showOptions(context, state, viewModel)
                        : null,
                    icon: Icon(
                      mode == CuePlaybackMode.continuous
                          ? Icons.tune_rounded
                          : _modeIcon(mode),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          EditorialSpacing.md,
          0,
          EditorialSpacing.md,
          ReadingWorkspaceSpacing.micro,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: ReadingWorkspaceSpacing.transportRow,
              ),
              child: Row(
                children: [
                  Text(playbackTimeLabel(position), style: timeStyle),
                  Expanded(
                    child: SizedBox(
                      height: ReadingWorkspaceSpacing.transportRow,
                      child: Slider(
                        key: const ValueKey('playbackPositionSlider'),
                        min: 0,
                        max: (duration ?? 1).toDouble(),
                        value: canSeek
                            ? position.toDouble().clamp(0, duration.toDouble())
                            : 0,
                        secondaryTrackValue: bufferedTrackValue,
                        secondaryActiveColor: theme.colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.45),
                        semanticFormatterCallback: (value) =>
                            playbackTimeLabel(value.round()),
                        onChanged: canSeek
                            ? (value) => setState(() => _dragPosition = value)
                            : null,
                        onChangeEnd: canSeek
                            ? (value) {
                                setState(() => _dragPosition = null);
                                unawaited(() async {
                                  await viewModel.seekTo(value.round());
                                  widget.onExplicitSeek?.call();
                                }());
                              }
                            : null,
                      ),
                    ),
                  ),
                  Text(
                    duration == null ? '--:--' : playbackTimeLabel(duration),
                    style: timeStyle,
                  ),
                  const SizedBox(width: EditorialSpacing.xs),
                  speedControl,
                ],
              ),
            ),
            primaryControls,
            if (intensive)
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    '精聽 · ${switch (learning!.phase) {
                      IntensivePhase.blindListening => '盲聽',
                      IntensivePhase.englishShown => '英文',
                      IntensivePhase.bilingualShown => '雙語',
                    }}',
                    style: timeStyle,
                  ),
                  IconButton(
                    tooltip: '退出精聽',
                    style: controlStyle,
                    onPressed: viewModel.toggleIntensiveMode,
                    icon: const Icon(Icons.school_outlined),
                  ),
                  ActionChip(
                    label: Text(switch (learning.phase) {
                      IntensivePhase.blindListening => '顯示英文',
                      IntensivePhase.englishShown => '顯示中文',
                      IntensivePhase.bilingualShown => '重新遮蔽',
                    }),
                    onPressed: viewModel.revealNext,
                  ),
                ],
              ),
            if (state.errorMessage != null &&
                state.status != PlayerLoadStatus.error)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  state.errorMessage!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
