import 'package:fl_clash/custom/proxy_ip_probe.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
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

  test('IpPureInfo.tryParseJson parses full IPPure MyIP-Info-API payload', () {
    const payload = '''
{
  "ip": "74.50.96.158",
  "asn": 29802,
  "asOrganization": "HIVELOCITY, Inc.",
  "country": "United States",
  "countryCode": "US",
  "region": "California",
  "regionCode": "CA",
  "city": "Los Angeles",
  "timezone": "America/Los_Angeles",
  "longitude": "-118.2666",
  "latitude": "34.0559",
  "postalCode": "90017",
  "fraudScore": 37,
  "isResidential": false,
  "isBroadcast": false
}
''';
    final info = IpPureInfo.tryParseJson(payload);

    expect(info, isNotNull);
    expect(info!.ip, '74.50.96.158');
    expect(info.asn, 29802);
    expect(info.asOrganization, 'HIVELOCITY, Inc.');
    expect(info.countryCode, 'US');
    expect(info.compactRegionLabel, 'US·CA');
    expect(info.countryLabel, 'United States (US)');
    expect(info.regionLabel, 'California (CA)');
    expect(info.city, 'Los Angeles');
    expect(info.postalCode, '90017');
    expect(info.timezone, 'America/Los_Angeles');
    expect(info.coordinatesLabel, '34.0559, -118.2666');
    expect(info.ipType, IpType.hosting);
    expect(info.isBroadcast, isFalse);
    expect(info.fraudScore, 37);
    expect(info.qualityLevel, IpQualityLevel.good);
    expect(info.isExtremeRisk, isFalse);
  });

  test('IpPureInfo handles thresholds, compact region dedupe, and bad JSON', () {
    expect(IpPureInfo.tryParseJson(''), isNull);
    expect(IpPureInfo.tryParseJson('not-json'), isNull);
    expect(IpPureInfo.tryParseJson('{"countryCode":"US"}'), isNull);

    final hk = IpPureInfo.tryParseJson(
      '{"ip":"1.1.1.1","countryCode":"hk","regionCode":"HK","isResidential":true,"fraudScore":55}',
    );
    expect(hk?.compactRegionLabel, 'HK');
    expect(hk?.ipType, IpType.residential);
    expect(hk?.qualityLevel, IpQualityLevel.normal);
    expect(hk?.isExtremeRisk, isFalse);

    final high = IpPureInfo.tryParseJson(
      '{"ip":"1.1.1.2","countryCode":"SG","isResidential":false,"isBroadcast":true,"fraudScore":74}',
    );
    expect(high?.qualityLevel, IpQualityLevel.risky);
    expect(high?.isExtremeRisk, isFalse);

    final extreme = IpPureInfo.tryParseJson(
      '{"ip":"1.1.1.3","countryCode":"SG","isResidential":false,"isBroadcast":true,"fraudScore":88}',
    );
    expect(extreme?.qualityLevel, IpQualityLevel.risky);
    expect(extreme?.isExtremeRisk, isTrue);
  });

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
              info: IpPureInfo(
                ip: '1.1.1.1',
                countryCode: 'US',
                regionCode: 'CA',
                isResidential: true,
                fraudScore: 12,
              ),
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
    expect(state['node-b']?.info?.compactRegionLabel, 'US·CA');
  });

  for (final type in ProxyCardType.values) {
    testWidgets(
      'ProxyCard (${type.name}) renders IPPure pills and opens full detail sheet',
      (tester) async {
        const ip = '74.50.96.158';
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
                  info: IpPureInfo(
                    ip: ip,
                    asn: 29802,
                    asOrganization: 'HIVELOCITY, Inc.',
                    country: 'United States',
                    countryCode: 'US',
                    region: 'California',
                    regionCode: 'CA',
                    city: 'Los Angeles',
                    timezone: 'America/Los_Angeles',
                    longitude: '-118.2666',
                    latitude: '34.0559',
                    postalCode: '90017',
                    fraudScore: 37,
                    isResidential: false,
                    isBroadcast: false,
                  ),
                ),
              }),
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

        expect(find.text('US·CA'), findsOneWidget);
        expect(find.text('机房·原生'), findsOneWidget);
        expect(find.text(ip), findsOneWidget);
        expect(find.text('质量 优 37'), findsOneWidget);

        final regionRect = tester.getRect(find.text('US·CA'));
        final attrRect = tester.getRect(find.text('机房·原生'));
        final ipRect = tester.getRect(find.text(ip));
        final qualityRect = tester.getRect(find.text('质量 优 37'));

        expect(attrRect.left, greaterThanOrEqualTo(regionRect.right));
        expect(ipRect.top, greaterThanOrEqualTo(regionRect.bottom));
        expect(qualityRect.top, greaterThanOrEqualTo(regionRect.bottom));
        expect(ipRect.right, lessThanOrEqualTo(qualityRect.left));

        await tester.tap(find.text('质量 优 37'));
        await tester.pumpAndSettle();

        expect(
          find.descendant(of: find.byType(ListView), matching: find.text(ip)),
          findsOneWidget,
        );
        expect(find.text('37 / 100 (优)'), findsOneWidget);
        expect(find.text('United States (US)'), findsOneWidget);
        expect(find.text('California (CA)'), findsOneWidget);
        expect(find.text('Los Angeles'), findsOneWidget);
        expect(find.text('90017'), findsOneWidget);
        expect(find.text('America/Los_Angeles'), findsOneWidget);
        expect(find.text('34.0559, -118.2666'), findsOneWidget);

        await tester.drag(find.byType(ListView), const Offset(0, -300));
        await tester.pumpAndSettle();

        expect(find.text('HIVELOCITY, Inc.'), findsOneWidget);
        expect(find.text('AS29802'), findsOneWidget);
        expect(find.text('IPPure'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('ProxyCard masks IP when hideIp is enabled', (tester) async {
    const ip = '74.50.96.158';
    final container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        appSettingProvider.overrideWithBuild(
          (_, _) => const AppSettingProps(hideIp: true),
        ),
        proxyIpProbeProvider.overrideWith(
          () => _SeededProxyIpProbe(const {
            'US Node': ProxyIpProbeEntry(
              phase: ProxyIpProbePhase.ready,
              info: IpPureInfo(
                ip: ip,
                countryCode: 'US',
                regionCode: 'CA',
                isResidential: true,
                isBroadcast: false,
                fraudScore: 10,
              ),
            ),
          }),
        ),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
    container.read(viewSizeProvider.notifier).value = const Size(900, 600);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TestApp(
          locale: const Locale('zh'),
          homeBuilder: (child) => HostScaffold(body: child),
          child: Builder(
            builder: (_) => SizedBox(
              width: 240,
              height: getItemHeight(ProxyCardType.standard),
              child: const ProxyCard(
                groupName: 'group',
                testUrl: _testUrl,
                proxy: Proxy(name: 'US Node', type: 'Shadowsocks'),
                groupType: GroupType.Selector,
                type: ProxyCardType.standard,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('*****'), findsOneWidget);
    expect(find.text(ip), findsNothing);
    expect(find.text('质量 优 10'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ProxyCard handles narrow width, IPv6, probing, and failed states cleanly',
    (tester) async {
      const ipv6 = '2001:0db8:85a3:0000:0000:8a2e:0370:7334';
      final container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          proxyIpProbeProvider.overrideWith(
            () => _SeededProxyIpProbe(const {
              'IPv6 Node': ProxyIpProbeEntry(
                phase: ProxyIpProbePhase.ready,
                info: IpPureInfo(
                  ip: ipv6,
                  countryCode: 'US',
                  regionCode: 'CA',
                  isResidential: false,
                  isBroadcast: true,
                  fraudScore: 88,
                ),
              ),
              'Probing Node': ProxyIpProbeEntry(
                phase: ProxyIpProbePhase.probing,
              ),
              'Failed Node': ProxyIpProbeEntry(phase: ProxyIpProbePhase.failed),
            }),
          ),
        ],
      );
      addTearDown(container.dispose);
      globalState.container = container;
      container.read(viewSizeProvider.notifier).value = const Size(900, 600);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TestApp(
            locale: const Locale('ru'),
            homeBuilder: (child) => HostScaffold(body: child),
            child: Builder(
              builder: (_) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final name in const [
                    'IPv6 Node',
                    'Probing Node',
                    'Failed Node',
                  ])
                    SizedBox(
                      width: 110,
                      height: getItemHeight(ProxyCardType.compact),
                      child: ProxyCard(
                        groupName: 'group',
                        testUrl: _testUrl,
                        proxy: Proxy(name: name, type: 'Shadowsocks'),
                        groupType: GroupType.Selector,
                        type: ProxyCardType.compact,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text(ipv6), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
