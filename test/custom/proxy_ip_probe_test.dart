import 'package:fl_clash/custom/proxy_ip_probe.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/ip_quality.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/proxies/card.dart';
import 'package:fl_clash/views/proxies/common.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _testUrl = 'https://example.com/generate_204';

class _SeededProxyIpProbe extends ProxyIpProbeNotifier {
  _SeededProxyIpProbe(this._initial);

  final Map<String, ProxyIpProbeEntry> _initial;

  @override
  Map<String, ProxyIpProbeEntry> build() => _initial;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ignores non-dialing built-in outbounds', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final notifier = container.read(proxyIpProbeProvider.notifier);
    notifier.enqueue('');
    notifier.enqueue('REJECT');
    notifier.enqueue('REJECT-DROP');
    notifier.enqueue('PASS');

    expect(container.read(proxyIpProbeProvider), isEmpty);
  });

  test('cancelPending clears probing entries without info', () {
    final container = ProviderContainer(
      overrides: [
        proxyIpProbeProvider.overrideWith(
          () => _SeededProxyIpProbe(const {
            'node-a': ProxyIpProbeEntry(phase: ProxyIpProbePhase.probing),
            'node-b': ProxyIpProbeEntry(
              phase: ProxyIpProbePhase.probing,
              info: IpInfo(ip: '1.1.1.1', countryCode: 'US'),
              qualityReady: true,
            ),
          }),
        ),
      ],
    );
    addTearDown(container.dispose);

    container.read(proxyIpProbeProvider.notifier).cancelPending();

    final state = container.read(proxyIpProbeProvider);
    expect(state.containsKey('node-a'), isFalse);
    expect(state['node-b']?.phase, ProxyIpProbePhase.ready);
    expect(state['node-b']?.info?.countryCode, 'US');
  });

  for (final type in ProxyCardType.values) {
    testWidgets(
      'ProxyCard (${type.name}) renders country, IP type, and IP quality row',
      (tester) async {
        const ip = '203.0.113.10';
        final container = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(TestProfiles.new),
            delayDataSourceProvider.overrideWithBuild(
              (_, _) => {
                _testUrl: {'US Node': 88},
              },
            ),
            proxyIpProbeProvider.overrideWith(
              () => _SeededProxyIpProbe(const {
                'US Node': ProxyIpProbeEntry(
                  phase: ProxyIpProbePhase.ready,
                  info: IpInfo(ip: ip, countryCode: 'us'),
                  qualityReady: true,
                ),
              }),
            ),
            ipQualityProvider(ip).overrideWith(
              (ref) async => const IpQuality(
                ip: ip,
                source: IpQualitySource.ipApiCom,
                type: IpType.residential,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        globalState.container = container;
        container.read(viewSizeProvider.notifier).value = const Size(900, 600);

        tester.view.physicalSize = const Size(900, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TestApp(
              locale: const Locale('zh'),
              homeBuilder: (child) => HostScaffold(body: child),
              child: Builder(
                builder: (_) => SizedBox(
                  width: 240,
                  height: getItemHeight(type),
                  child: ProxyCard(
                    groupName: 'group',
                    testUrl: _testUrl,
                    proxy: const Proxy(name: 'US Node', type: 'Shadowsocks'),
                    groupType: GroupType.Selector,
                    type: type,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('US'), findsOneWidget);
        expect(find.text('住宅'), findsOneWidget);
        expect(find.text('质量 优'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
