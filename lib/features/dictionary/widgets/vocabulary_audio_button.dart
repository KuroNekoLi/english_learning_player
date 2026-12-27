import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/account/account_scope_providers.dart';
import '../dictionary_dependencies.dart';
import '../services/vocabulary_query_providers.dart';

typedef VocabularyAudioActions = ({
  Future<bool> Function(
    VocabularySegmentKey,
    Object,
    bool Function(),
    void Function(),
  )
  play,
  Future<void> Function(Object) stop,
});

final vocabularyAudioActionsProvider = Provider<VocabularyAudioActions>((ref) {
  return (
    play: (request, owner, alive, started) async {
      final remote = await ref.read(vocabularyRemoteProvider.future);
      if (remote == null || !alive() || !ref.mounted) return false;
      final playback = await ref.read(originalContextPlaybackProvider.future);
      bool current() {
        if (!alive() || !ref.mounted || ref.read(localResetGateProvider)) {
          return false;
        }
        final account = ref.read(accountScopeProvider);
        return account.ownerId == request.ownerId &&
            account.cloudUid == request.cloudUid &&
            identical(ref.read(vocabularyRemoteProvider).asData?.value, remote);
      }

      if (!current()) return false;
      return playback.playVerified(
        owner: owner,
        startMs: request.occurrence.startMs,
        endMs: request.occurrence.endMs,
        sourceLoader: () => remote.openAudio(request.occurrence),
        accessCurrent: current,
        onStarted: started,
      );
    },
    stop: (owner) async {
      if (!ref.mounted) return;
      await ref
          .read(originalContextPlaybackProvider)
          .asData
          ?.value
          .stopIfOwned(owner);
    },
  );
});

final class VocabularyAudioButton extends ConsumerStatefulWidget {
  const VocabularyAudioButton({super.key, required this.request});
  final VocabularySegmentKey request;
  @override
  ConsumerState<VocabularyAudioButton> createState() =>
      _VocabularyAudioButtonState();
}

final class _VocabularyAudioButtonState
    extends ConsumerState<VocabularyAudioButton> {
  final _owner = Object();
  VocabularyAudioActions? _actions;
  int _attempt = 0;
  bool _busy = false, _playing = false, _failed = false;

  Future<void> _stop() async {
    ++_attempt;
    final actions = _actions;
    if (mounted) {
      setState(() {
        _busy = false;
        _playing = false;
      });
    }
    if (actions != null) await actions.stop(_owner).catchError((Object _) {});
  }

  Future<void> _start() async {
    if (_busy) {
      await _stop();
      return;
    }
    final attempt = ++_attempt;
    final actions = ref.read(vocabularyAudioActionsProvider);
    _actions = actions;
    bool current() => mounted && _attempt == attempt;
    setState(() {
      _busy = true;
      _failed = false;
    });
    var ok = false;
    try {
      ok = await actions.play(widget.request, _owner, current, () {
        if (current()) setState(() => _playing = true);
      });
    } catch (_) {
      ok = false;
    }
    if (current()) {
      setState(() {
        _busy = false;
        _playing = false;
        _failed = !ok;
      });
    }
  }

  @override
  void didUpdateWidget(covariant VocabularyAudioButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.occurrence.key != widget.request.occurrence.key ||
        oldWidget.request.ownerId != widget.request.ownerId ||
        oldWidget.request.cloudUid != widget.request.cloudUid) {
      unawaited(_stop());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_busy) {
      ref.listen(vocabularyRemoteProvider, (old, next) {
        if (old?.asData?.value != null &&
            !identical(old?.asData?.value, next.asData?.value)) {
          unawaited(_stop());
        }
      });
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          onPressed: _start,
          icon: Icon(_busy ? Icons.stop : Icons.volume_up_outlined),
          label: Text(
            _playing
                ? '停止原音'
                : _busy
                ? '取消載入'
                : '播放原音',
          ),
        ),
        if (_failed) const Text('原音暫時無法播放，請重試。'),
      ],
    );
  }

  @override
  void dispose() {
    ++_attempt;
    final actions = _actions;
    if (actions != null) {
      unawaited(actions.stop(_owner).catchError((Object _) {}));
    }
    super.dispose();
  }
}
