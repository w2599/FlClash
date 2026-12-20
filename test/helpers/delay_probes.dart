import 'dart:async';

import 'package:fl_clash/core/core.dart';
import 'package:mocktail/mocktail.dart';

import 'core_mocks.dart';

Future<DelayResult> delayCall(MockCoreApi api, [String? proxy, String? url]) =>
    api.testDelay(
      proxy ?? any(),
      url: url ?? any(named: 'url'),
      timeout: any(named: 'timeout'),
      abort: any(named: 'abort'),
    );

class DelayProbe {
  DelayProbe(this.name, this.url, this.timeout, Future<void>? abort) {
    unawaited(
      abort?.then((_) {
        if (!_answer.isCompleted) {
          aborted = true;
          fail(const CoreMethodException(code: 'cancelled', message: ''));
        }
      }),
    );
  }

  final String name;
  final String url;
  final int? timeout;
  final Completer<DelayResult> _answer = Completer();
  bool aborted = false;

  bool get inFlight => !_answer.isCompleted;

  Future<DelayResult> get future => _answer.future;

  void answer(int value) =>
      _answer.complete(DelayResult(name: name, url: url, value: value));

  void fail(Object error) => _answer.completeError(error);
}

List<DelayProbe> stubDelayProbes(
  MockCoreApi api, [
  void Function(DelayProbe probe)? drive,
]) {
  final probes = <DelayProbe>[];
  when(() => delayCall(api)).thenAnswer((invocation) {
    final probe = DelayProbe(
      invocation.positionalArguments[0] as String,
      invocation.namedArguments[#url] as String,
      invocation.namedArguments[#timeout] as int?,
      invocation.namedArguments[#abort] as Future<void>?,
    );
    probes.add(probe);
    if (drive != null) {
      scheduleMicrotask(() => drive(probe));
    }
    return probe.future;
  });
  return probes;
}
