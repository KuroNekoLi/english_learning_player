import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/audio/audio_engine.dart';
import '../widgets/edition_widgets.dart';
import '../../providers/practice_view_model.dart';
import 'waveform_view.dart';

class TransportView extends ConsumerWidget {
  const TransportView({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(practiceProvider);
    final vm = ref.read(practiceProvider.notifier);
    final audio = ref.watch(playbackProvider).asData?.value;
    final playing = audio?.playing == true;
    final done = audio?.processingState == AudioProcessingState.completed;
    final canSkip = p.exercise == Exercise.listen && !p.review;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (p.error)
          Semantics(
            liveRegion: true,
            child: TextButton.icon(
              onPressed: vm.replay,
              icon: const Icon(Icons.refresh),
              label: const Text('音訊無法播放，點此重試'),
            ),
          )
        else
          const WaveformView(),
        const SizedBox(height: 4),
        Wrap(
          alignment: WrapAlignment.spaceEvenly,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _speed(p, vm),
            if (canSkip)
              IconButton(
                tooltip: '上一句',
                onPressed: p.at == 0 ? null : () => vm.go(p.at - 1),
                icon: const Icon(Icons.skip_previous_rounded, size: 26),
              )
            else
              IconButton(
                tooltip: '重聽這句',
                onPressed: vm.replay,
                icon: const Icon(Icons.replay_rounded),
              ),
            _play(context, p, vm, playing, done),
            if (canSkip)
              IconButton(
                tooltip: p.last ? '前往測驗' : '播放下一句',
                onPressed: vm.next,
                icon: const Icon(Icons.skip_next_rounded, size: 26),
              ),
            IconButton(
              tooltip: p.repeat ? '關閉單句循環' : '單句循環',
              isSelected: p.repeat,
              style: IconButton.styleFrom(
                backgroundColor: p.repeat ? context.ink.activeSubtitle : null,
              ),
              onPressed: vm.loop,
              icon: const Icon(Icons.repeat_one_rounded),
              selectedIcon: Icon(
                Icons.repeat_one_on_rounded,
                color: context.ink.primary,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _play(
    BuildContext context,
    Practice p,
    PracticeViewModel vm,
    bool playing,
    bool done,
  ) => IconButton.filled(
    tooltip: p.error
        ? '重試'
        : playing
        ? '暫停'
        : done
        ? '再聽一次'
        : '播放',
    style: IconButton.styleFrom(
      backgroundColor: context.ink.primary,
      foregroundColor: context.ink.onPrimary,
      minimumSize: const Size.square(60),
    ),
    onPressed: vm.toggle,
    icon: Icon(
      playing
          ? Icons.pause_rounded
          : done
          ? Icons.replay_rounded
          : Icons.play_arrow_rounded,
      size: 32,
    ),
  );

  Widget _speed(Practice p, PracticeViewModel vm) => Tooltip(
    message: '切換語速',
    child: TextButton(
      onPressed: vm.speed,
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.all(4),
      ),
      child: Text(p.speed == 1 ? '1×' : '${p.speed}×'),
    ),
  );
}
