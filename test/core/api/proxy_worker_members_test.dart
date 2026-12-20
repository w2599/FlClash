import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/core_mocks.dart';

void main() {
  GroupInfo selector(String name, {String? now, required List<String> all}) =>
      GroupInfo(
        name: name,
        type: 'Selector',
        now: now,
        all: all,
        testUrl: '',
        hidden: false,
        icon: '',
        emptyFallback: '',
      );

  test('keeps the first occurrence of each proxy name per group', () async {
    const local = ['hy2_oc', 'hy2_server00'];
    final worker = ProxyWorker();
    addTearDown(worker.close);
    worker.apply(
      DecodedProxiesReset(
        ProxyGroupsDto(
          order: const ['Proxy', 'Other'],
          groups: [
            selector(
              'Proxy',
              now: 'hy2_server00',
              all: const [...local, 'DIRECT', ...local, 'Tokyo'],
            ),
            selector('Other', all: local),
          ],
          nodes: [
            for (final name in local) NodeInfo(name: name, type: 'Hysteria2'),
            const NodeInfo(name: 'DIRECT', type: 'Direct'),
            const NodeInfo(name: 'Tokyo', type: 'ss', provider: 'remote'),
          ],
        ),
      ),
    );

    final groups = (await worker.build(
      sortType: ProxiesSortType.none,
      delayMap: const {},
      selectedMap: const {},
      defaultTestUrl: 'https://example.com/generate_204',
    ))!;
    expect(groups.first.all.map((p) => p.name), [...local, 'DIRECT', 'Tokyo']);
    expect(groups.first.now, 'hy2_server00');
    expect(groups.last.all.map((p) => p.name), local);
  });
}
