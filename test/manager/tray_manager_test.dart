import 'dart:async';

import 'package:fl_clash/common/app_localizations.dart';
import 'package:fl_clash/common/app_ports.dart';
import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/common/tray.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/manager/hotkey_manager.dart';
import 'package:fl_clash/manager/locale_manager.dart';
import 'package:fl_clash/manager/tray_manager.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:mocktail/mocktail.dart';
import 'package:native/tray.dart';

import '../helpers/core_mocks.dart';
import '../helpers/fake_desktop_window.dart';
import '../helpers/fake_tray_host.dart';
import '../helpers/test_profiles.dart';
import '../helpers/test_app.dart';

class _RecordingSystemAction extends SystemAction {
  static int updateTrayCount = 0;
  static final List<String> updateTrayLocales = <String>[];

  @override
  Future<void> updateTray() async {
    updateTrayCount++;
    updateTrayLocales.add(Intl.getCurrentLocale());
  }
}

class _FailingSystemAction extends SystemAction {
  @override
  Future<void> updateTray() async {
    throw StateError('tray boom');
  }
}

class _ShowingSystemAction extends SystemAction {
  @override
  Future<void> updateTray() {
    return Tray.instance.show(
      const TraySpec(
        icon: TrayIcon.asset('assets/images/tray/unix/status_1.png'),
        toolTip: 'FlClash',
      ),
    );
  }
}

class _SlowFirstFailureSystemAction extends SystemAction {
  static int updateTrayCount = 0;
  static Completer<void> firstUpdate = Completer<void>();

  @override
  Future<void> updateTray() async {
    if (updateTrayCount++ == 0) {
      await firstUpdate.future;
      throw StateError('tray boom');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;
  late FakeDesktopWindow fakeWindow;
  late FakeTrayHost trayHost;

  setUpAll(() async {
    loadAppLocalizations(const Locale('en'));
  });

  setUp(() {
    _RecordingSystemAction.updateTrayCount = 0;
    _RecordingSystemAction.updateTrayLocales.clear();
    trayHost = FakeTrayHost();
    Tray.instance.resetForTesting(trayHost);
    fakeWindow = FakeDesktopWindow().install();
  });

  tearDown(() {
    container.dispose();
  });

  void emitTrayEvent(TraySignalKind kind) {
    trayHost.emit(kind);
  }

  Future<void> pumpTrayManager(
    WidgetTester tester, {
    SystemAction Function()? systemAction,
  }) async {
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        systemActionProvider.overrideWith(
          systemAction ?? _RecordingSystemAction.new,
        ),
      ],
    );
    globalState.container = container;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const HostApp(home: TrayManager(child: SizedBox.shrink())),
      ),
    );
    await tester.pump();
  }

  Future<void> pumpLocalizedTrayManager(
    WidgetTester tester,
    Locale locale,
  ) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: HostApp(
          locale: locale,
          home: const LocaleManager(
            child: TrayManager(child: SizedBox.shrink()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders its child untouched', (tester) async {
    await pumpTrayManager(tester);

    expect(find.byType(SizedBox), findsOneWidget);
  });

  testWidgets('activating the icon brings the window back', (tester) async {
    await pumpTrayManager(tester);
    fakeWindow.calls.clear();

    emitTrayEvent(TraySignalKind.iconActivated);
    await tester.pumpAndSettle();
    // A macOS host arms the Dock settle timer on show; drain it so the binding
    // ends the test with no pending timer.
    await tester.pump(const Duration(seconds: 1));

    expect(fakeWindow.methods, containsAll(<String>['show', 'focus']));
  });

  testWidgets('a menu request is forwarded to the tray', (tester) async {
    await pumpTrayManager(tester);

    emitTrayEvent(TraySignalKind.menuRequested);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('a tray state change pushes the tray forward', (tester) async {
    await pumpTrayManager(tester);
    _RecordingSystemAction.updateTrayCount = 0;

    container
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith(mixedPort: state.mixedPort + 1));
    await tester.pumpAndSettle();

    expect(_RecordingSystemAction.updateTrayCount, 1);
  });

  testWidgets('an unchanged tray state does not touch the tray', (
    tester,
  ) async {
    await pumpTrayManager(tester);
    _RecordingSystemAction.updateTrayCount = 0;

    container
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith(mixedPort: state.mixedPort));
    await tester.pumpAndSettle();

    expect(_RecordingSystemAction.updateTrayCount, 0);
  });

  group('a tray that lists groups', () {
    Group probe(String now) => Group(
      name: 'Auto',
      type: GroupType.URLTest,
      hidden: false,
      now: now,
      all: const [
        Proxy(name: 'A', type: 'Direct'),
        Proxy(name: 'B', type: 'Direct'),
      ],
    );

    Future<void> pumpListing(WidgetTester tester) async {
      trayPort = AppTray.forPlatform(isMacOS: true, isWindows: false);
      addTearDown(() => trayPort = null);
      await pumpTrayManager(tester);
      container.read(groupsProvider.notifier).value = [probe('A')];
      await tester.pumpAndSettle();
      _RecordingSystemAction.updateTrayCount = 0;
    }

    testWidgets('pushes the tray when the core picks another proxy', (
      tester,
    ) async {
      await pumpListing(tester);

      container.read(groupsProvider.notifier).value = [probe('B')];
      await tester.pumpAndSettle();

      expect(_RecordingSystemAction.updateTrayCount, 1);
      expect(container.read(trayStateProvider).selectedNames, {'Auto': 'B'});
    });

    testWidgets('pushes the tray when a delay arrives', (tester) async {
      await pumpListing(tester);

      container
          .read(delayDataSourceProvider.notifier)
          .setDelay(const Delay(name: 'A', url: defaultTestUrl, value: 42));
      await tester.pump(renderThrottleDuration);
      await tester.pumpAndSettle();

      expect(_RecordingSystemAction.updateTrayCount, 1);
    });

    testWidgets('the open menu shares targets and progress with the hotkey', (
      tester,
    ) async {
      final events = StreamController<int>();
      addTearDown(events.close);
      final mocks = coreMocks();
      final requests = <(String, String)>[];
      final answers = <Completer<void>>[];
      when(
        () => mocks.api.testDelay(
          any(),
          url: any(named: 'url'),
          timeout: any(named: 'timeout'),
          abort: any(named: 'abort'),
        ),
      ).thenAnswer((call) async {
        final name = call.positionalArguments.single as String;
        final url = call.namedArguments[#url] as String;
        requests.add((name, url));
        final answer = Completer<void>();
        answers.add(answer);
        await answer.future;
        return DelayResult(name: name, url: url, value: 42);
      });
      container = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(mocks.controller),
          profilesProvider.overrideWith(TestProfiles.new),
          isDeveloperBuildProvider.overrideWithValue(false),
        ],
      );
      globalState.container = container;
      trayPort = AppTray.forPlatform(isMacOS: true, isWindows: false);
      addTearDown(() => trayPort = null);
      Tray.instance.resetForTesting(trayHost);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TrayManager(
            child: HotKeyManager(
              registerHotKeys: ({required specs}) => const [],
              hotKeyEventSource: () => events.stream,
              child: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      final groups = container.read(groupsProvider.notifier);
      groups.value = [probe('A')];
      await tester.pumpAndSettle();
      trayHost.emit(TraySignalKind.menuRequested);
      await tester.pump();
      TrayItem action() => trayHost.lastShown!.menu.singleWhere(
        (entry) => entry.label == currentAppLocalizations.actionDelayTest,
      );
      final id = action().id;
      const url = 'https://new.test';
      groups.value = [
        probe('C').copyWith(
          testUrl: url,
          all: const [
            Proxy(name: 'C', type: 'Direct'),
            Proxy(name: 'D', type: 'Direct'),
          ],
        ),
        probe('A').copyWith(name: 'Hidden', hidden: true),
      ];
      trayHost.emit(TraySignalKind.itemSelected, id);
      await tester.pump();
      expect(requests, [('C', url), ('D', url)]);
      for (final answer in answers) {
        answer.complete();
      }
      await tester.pumpAndSettle();
      expect(action().enabled, isTrue);
      requests.clear();
      answers.clear();

      events.add(HotAction.delayTest.index);
      await tester.pumpAndSettle();
      expect(requests, [('C', url), ('D', url)]);
      expect(action().id, id);
      expect(action().enabled, isFalse);
      expect(action().progress, 0);
      answers.first.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(action().progress, 50);
      trayHost.emit(TraySignalKind.itemSelected, id);
      events.add(HotAction.delayTest.index);
      await tester.pump();
      expect(requests, hasLength(2));
      answers.last.complete();
      await tester.pumpAndSettle(const Duration(milliseconds: 1));
      expect(action().progress, 100);
      expect(action().enabled, isTrue);
      expect(trayHost.openMenuCount, 1);
      await tester.pump(renderThrottleDuration);
      expect(action().progress, isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a fast batch shows progress before the regular refresh', (
      tester,
    ) async {
      await pumpListing(tester);
      final pending = container.read(pendingDelayTestsProvider.notifier);
      const keys = ['Echo', 'Tokyo'];
      pending.queue(keys, groupKeys: keys);
      await tester.pump();
      container
          .read(delayDataSourceProvider.notifier)
          .setDelay(const Delay(name: 'Echo', url: defaultTestUrl, value: 89));
      pending.finish('Echo');
      await tester.pump(const Duration(milliseconds: 100));
      expect(container.read(trayDelaysProvider).groupProgress, 50);
      pending.clear();
      await tester.pump();
      expect(container.read(trayDelaysProvider).groupProgress, isNull);
    });

    testWidgets('batches progress but locks and unlocks immediately', (
      tester,
    ) async {
      await pumpListing(tester);
      final pending = container.read(pendingDelayTestsProvider.notifier);
      final keys = List.generate(45000, (i) => 'node-$i');
      pending.queue(keys, groupKeys: keys);
      await tester.pump();
      expect(container.read(trayDelaysProvider).groupProgress, 0);
      expect(_RecordingSystemAction.updateTrayCount, 1);
      for (final key in keys.take(22500)) {
        pending.finish(key);
      }
      await tester.pump();
      expect(_RecordingSystemAction.updateTrayCount, 1);
      await tester.pump(renderThrottleDuration);
      expect(container.read(trayDelaysProvider).groupProgress, 50);
      expect(_RecordingSystemAction.updateTrayCount, 2);
      for (final key in keys.skip(22500)) {
        pending.finish(key);
      }
      await tester.pump();
      expect(container.read(trayDelaysProvider).groupProgress, 100);
      expect(_RecordingSystemAction.updateTrayCount, 3);
      pending.queue(['A'], groupKeys: ['A']);
      await tester.pump(renderThrottleDuration);
      expect(container.read(trayDelaysProvider).groupProgress, 0);
      pending.finish('A');
      await tester.pump();
      await tester.pump(renderThrottleDuration);
      expect(container.read(trayDelaysProvider).groupProgress, isNull);
    });
  });

  testWidgets('a failed tray update is reported instead of thrown', (
    tester,
  ) async {
    await pumpTrayManager(tester, systemAction: _FailingSystemAction.new);

    container
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith(mixedPort: state.mixedPort + 1));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('a tray the platform refuses is logged with its reason', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final wasAttached = globalState.isAttach;
    globalState.isAttach = true;
    addTearDown(() => globalState.isAttach = wasAttached);
    logPort = globalState.addLog;
    addTearDown(() => logPort = null);
    trayHost.showFailure = 'called off the main thread';
    // setUp's queue sits in the real zone, which never runs in a fake-async body.
    Tray.instance.resetForTesting(trayHost);
    await pumpTrayManager(tester, systemAction: _ShowingSystemAction.new);

    container
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith(mixedPort: state.mixedPort + 1));
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;

    expect(
      container.read(logsProvider).list.map((log) => log.payload),
      contains(contains('called off the main thread')),
    );
  });

  testWidgets('a change made during a failing update still reaches the tray', (
    tester,
  ) async {
    _SlowFirstFailureSystemAction.updateTrayCount = 0;
    _SlowFirstFailureSystemAction.firstUpdate = Completer<void>();
    await pumpTrayManager(
      tester,
      systemAction: _SlowFirstFailureSystemAction.new,
    );

    for (var i = 0; i < 2; i++) {
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith(mixedPort: state.mixedPort + 1));
      await tester.pump();
    }
    expect(_SlowFirstFailureSystemAction.updateTrayCount, 1);

    _SlowFirstFailureSystemAction.firstUpdate.complete();
    await tester.pumpAndSettle();

    expect(_SlowFirstFailureSystemAction.updateTrayCount, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a language switch pushes the tray in the new language', (
    tester,
  ) async {
    addTearDown(() => loadAppLocalizations(const Locale('en')));
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        systemActionProvider.overrideWith(_RecordingSystemAction.new),
      ],
    );
    globalState.container = container;
    await pumpLocalizedTrayManager(tester, const Locale('en'));
    _RecordingSystemAction.updateTrayCount = 0;
    _RecordingSystemAction.updateTrayLocales.clear();

    await pumpLocalizedTrayManager(tester, const Locale('zh', 'CN'));

    expect(_RecordingSystemAction.updateTrayCount, 1);
    expect(_RecordingSystemAction.updateTrayLocales, <String>['zh']);
  });

  testWidgets('the locale a language switch starts from does not push twice', (
    tester,
  ) async {
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        systemActionProvider.overrideWith(_RecordingSystemAction.new),
      ],
    );
    globalState.container = container;
    await pumpLocalizedTrayManager(tester, const Locale('en'));
    _RecordingSystemAction.updateTrayCount = 0;

    await pumpLocalizedTrayManager(tester, const Locale('en'));

    expect(_RecordingSystemAction.updateTrayCount, 0);
  });

  testWidgets('tray events stop being handled after disposal', (tester) async {
    await pumpTrayManager(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    fakeWindow.calls.clear();

    emitTrayEvent(TraySignalKind.iconActivated);
    await tester.pumpAndSettle();

    expect(fakeWindow.methods, isEmpty);
  });
}
