import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/edition_widgets.dart';
import '../../domain/envelopes.dart';
import '../../providers/practice_view_model.dart';

class WaveformView extends ConsumerWidget {
  const WaveformView({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clip = ref.watch(practiceProvider).audio;
    final audio = ref.watch(playbackProvider).asData?.value;
    final duration = audio?.durationMs ?? 0;
    final ratio = duration > 0
        ? ((audio?.positionMs ?? 0) / duration).clamp(0.0, 1.0)
        : 0.0;
    void seek(double value) => ref.read(practiceProvider.notifier).seek(value);
    return LayoutBuilder(
      builder: (context, box) {
        return Semantics(
          label: '本句播放位置',
          value: '${(100 * ratio).round()}%',
          increasedValue: '${(100 * ratio + 10).round().clamp(0, 100)}%',
          decreasedValue: '${(100 * ratio - 10).round().clamp(0, 100)}%',
          onIncrease: () => seek(ratio + .1),
          onDecrease: () => seek(ratio - .1),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (e) => seek(e.localPosition.dx / box.maxWidth),
              onHorizontalDragEnd: (e) =>
                  seek(e.localPosition.dx / box.maxWidth),
              child: CustomPaint(
                size: Size(box.maxWidth, 52),
                painter: _Recording(
                  envelopes[clip.key] ?? '',
                  ratio,
                  context.ink.primary,
                  context.ink.divider,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Recording extends CustomPainter {
  _Recording(this.values, this.ratio, this.played, this.remaining);
  final String values;
  final double ratio;
  final Color played, remaining;
  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final dx = size.width / values.length;
    final brush = Paint()
      ..strokeWidth = dx * .57
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < values.length; i++) {
      final height = 1 + (values.codeUnitAt(i) - 65) * .76;
      final x = (i + .5) * dx;
      brush.color = x <= size.width * ratio ? played : remaining;
      canvas.drawLine(
        Offset(x, size.height / 2 - height),
        Offset(x, size.height / 2 + height),
        brush,
      );
    }
  }

  @override
  bool shouldRepaint(_Recording old) =>
      ratio != old.ratio ||
      values != old.values ||
      played != old.played ||
      remaining != old.remaining;
}
