import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/mitm.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/dashboard/widgets/live_status.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/host_scaffold.dart';
import '../../helpers/test_app.dart';
import '../../helpers/test_profiles.dart';

void main() {
  testWidgets('the ignored TUN loopback key stays out of the warning card', (
    tester,
  ) async {
    const loopback = ConfigWarning(
      level: ConfigWarningLevel.warning,
      code: 'unsupported_key',
      path: 'tun.loopback-address',
      message: 'ignored loopback address',
    );
    const other = ConfigWarning(
      level: ConfigWarningLevel.warning,
      code: 'unsupported_key',
      path: 'tun.inet6-address',
      message: 'ignored IPv6 address',
    );
    final container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        mitmModulesToAgreeProvider.overrideWith((_) => const []),
        separateCoreProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
    container.read(coreStatusProvider.notifier).value = CoreStatus.connected;
    final warnings = container.read(configWarningsStateProvider.notifier);
    warnings.report(const [loopback]);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(
          locale: Locale('en'),
          child: HostScaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: SizedBox(height: 44, child: LiveStatusButton()),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Live status'), findsNothing);
    expect(container.read(configWarningsStateProvider), [loopback]);

    warnings.report(const [loopback, other]);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Config warnings, 1'), findsOneWidget);
    await tester.tap(find.byTooltip('Live status'));
    await tester.pumpAndSettle();
    expect(find.text(loopback.message), findsNothing);
    expect(find.text(other.message), findsOneWidget);
  });
}
