part of '../app.dart';

@Riverpod(keepAlive: true)
class PendingDelayTests extends _$PendingDelayTests
    with AutoDisposeNotifierMixin {
  final Map<String, DelayTestPhase> _phases = {};
  final _groupKeys = <String>{};
  int _groupTotal = 0;
  Timer? _resetProgress;

  @override
  Map<String, DelayTestPhase> build() {
    ref.onDispose(() => _resetProgress?.cancel());
    return const <String, DelayTestPhase>{};
  }

  bool get testingGroups => _groupKeys.isNotEmpty;

  int? get groupProgress => _groupTotal == 0
      ? null
      : (_groupTotal - _groupKeys.length) * 100 ~/ _groupTotal;

  void queue(Iterable<String> keys, {Iterable<String>? groupKeys}) {
    if (groupKeys != null) {
      _resetProgress?.cancel();
      _groupKeys.addAll(groupKeys);
      _groupTotal = _groupKeys.length;
    } else if (keys.isEmpty) {
      return;
    }
    for (final key in keys) {
      _phases[key] = DelayTestPhase.queued;
    }
    _publish();
  }

  void start(String key) {
    _phases[key] = DelayTestPhase.running;
    _publish();
  }

  void finish(String key) {
    if (_phases.remove(key) != null) {
      if (_groupKeys.remove(key) && _groupKeys.isEmpty) {
        _resetProgress = Timer(renderThrottleDuration, () {
          _groupTotal = 0;
          _publish();
        });
      }
      _publish();
    }
  }

  void clear() {
    if (_phases.isEmpty && _groupTotal == 0) {
      return;
    }
    _resetProgress?.cancel();
    _groupKeys.clear();
    _groupTotal = 0;
    _phases.clear();
    _publish();
  }

  // A copy per publish would make a run over n nodes O(n²). The view is live,
  // so a dependent selects what it needs instead of keeping the map.
  void _publish() {
    value = UnmodifiableMapView(_phases);
  }
}
