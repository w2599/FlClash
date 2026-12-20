import 'package:fl_clash/common/app_localizations.dart';
import 'package:fl_clash/common/tray.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:native/tray.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/fake_tray_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'groups put the last part of the selection and delay in separate columns',
    () async {
      const echo = '[provider1]🇺🇸 美国实验性 IEPL Echo';
      const tokyo = '[provider1]🇯🇵 日本实验性 IEPL Tokyo';
      const untested = 'Group  Untested  ';
      const delays = {
        echo: 144,
        tokyo: 89,
        'hy2_server00': 261,
        'DIRECT': 62,
        'B': -1,
        'C': -2,
      };
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      loadAppLocalizations(const Locale('en'));
      final host = FakeTrayHost();
      Tray.instance.resetForTesting(host);
      final tray = AppTray.forPlatform(isMacOS: true, isWindows: false);
      final container = ProviderContainer(
        overrides: [
          trayDelaysProvider.overrideWithValue(
            const TrayDelays(
              urlOf: {'Proxy': 'https://probe.test'},
              byUrl: {'https://probe.test': delays},
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final group = Group(
        name: 'Proxy',
        type: GroupType.Selector,
        all: [
          for (final name in [...delays.keys, untested])
            Proxy(name: name, type: 'Direct'),
        ],
      );
      final state = TrayState(
        mode: Mode.rule,
        port: 7890,
        autoLaunch: false,
        systemProxy: false,
        tunEnable: false,
        tunActive: false,
        isStart: true,
        groups: [group],
        showTrayTitle: false,
        developerBuild: false,
      );
      TrayItem submenu() =>
          host.lastShown!.menu.singleWhere((item) => item.label == 'Proxy');

      Future<void> checkSelection(String name, String detail) async {
        await tray.update(
          trayState: state.copyWith(selectedNames: {'Proxy': name}),
          traffic: const Traffic(),
          read: container.read,
        );
        expect(submenu().detail, detail);
      }

      await checkSelection(echo, 'Echo\t144');
      final children = submenu().items;
      expect(children.first.label, echo);
      expect(children.first.checked, isTrue);
      expect(children.map((item) => item.detail), [
        '144',
        '89',
        '261',
        '62',
        currentAppLocalizations.timeout,
        currentAppLocalizations.delayFailed,
        null,
      ]);

      await checkSelection(tokyo, 'Tokyo\t89');
      await checkSelection('hy2_server00', 'hy2_server00\t261');
      await checkSelection('DIRECT', 'DIRECT\t62');
      await checkSelection('B', 'B\t${currentAppLocalizations.timeout}');
      await checkSelection('C', 'C\t${currentAppLocalizations.delayFailed}');
      await checkSelection(untested, 'Untested\t');
    },
  );
}
