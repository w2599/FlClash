import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/core_mocks.dart';
import '../helpers/delay_probes.dart';
import '../helpers/test_profiles.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const otherProxy = Proxy(name: 'HK-01', type: 'ss');
  Group groupOf(String name, List<Proxy> all) =>
      Group(type: GroupType.Selector, name: name, hidden: false, all: all);

  late ProviderContainer container;
  late List<DelayProbe> probes;
  late ProxiesAction action;
  late PendingDelayTests pending;

  setUp(() {
    loadAppLocalizations(const Locale('en'));
    final mocks = coreMocks();
    probes = stubDelayProbes(mocks.api);
    container = ProviderContainer(
      overrides: [
        coreHandlerProvider.overrideWithValue(mocks.controller),
        profilesProvider.overrideWith(TestProfiles.new),
      ],
    );
    addTearDown(container.dispose);
    container.read(patchClashConfigProvider.notifier).value =
        const PatchClashConfig(testUrl: 'http://delay.test');
    action = container.read(proxiesActionProvider.notifier);
    pending = container.read(pendingDelayTestsProvider.notifier);
  });

  test('testing all counts shared targets once and blocks repeats', () async {
    const nodes = [
      Proxy(name: 'Echo-0', type: 'ss'),
      Proxy(name: 'Echo-1', type: 'ss'),
    ];
    container.read(groupsProvider.notifier).value = [
      groupOf('A', nodes),
      groupOf('B', nodes),
    ];
    final other = action.proxyDelayTest(otherProxy);
    final shared = action.proxyDelayTest(nodes.first);
    expect(pending.groupProgress, isNull);

    final run = action.delayTestGroups();
    await pumpEventQueue();
    expect(pending.groupProgress, 0);
    expect(probes, hasLength(3));
    probes[1].answer(147);
    await shared;
    expect(pending.groupProgress, 50);
    await action.delayTestGroups();
    expect(probes, hasLength(3));
    probes.last.fail(
      const CoreMethodException(code: 'internal_error', message: 'failed'),
    );
    await run;
    expect(pending.groupProgress, 100);
    expect(pending.testingGroups, isFalse);
    expect(probes.first.inFlight, isTrue);

    final again = action.delayTestGroups();
    expect(pending.groupProgress, 0);
    await pumpEventQueue();
    expect(probes, hasLength(5));
    probes.first.answer(74);
    await other;
    expect(pending.groupProgress, 0);
    probes[3].answer(-1);
    probes[4].answer(89);
    await again;
    expect(pending.groupProgress, 100);
  });

  test(
    'cancelling all releases the next run before old probes settle',
    () async {
      container.read(groupsProvider.notifier).value = [
        groupOf('A', const [otherProxy]),
      ];
      final first = action.delayTestGroups();
      await pumpEventQueue();
      action.cancelDelayTests();
      expect(pending.groupProgress, isNull);
      final second = action.delayTestGroups();
      await first;
      expect(pending.groupProgress, 0);
      expect(probes, hasLength(2));
      probes.last.answer(144);
      await second;
      expect(pending.groupProgress, 100);
    },
  );
}
