import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';

import 'core_api.dart';
import 'dto.dart';
import 'mapping.dart';

/// [CoreApi] answers in wire types; these read them as the app's models.
extension ModelApi on CoreApi {
  Future<CoreCapabilities> getCapabilities() async =>
      capabilitiesOf(await capabilities());

  Future<CoreMemoryStats> getMemoryStats({StatsView? view}) async =>
      memoryOf(await stats(view: view));

  Future<List<ExternalProvider>> getExternalProviders() async => [
    for (final info in await providers()) providerOf(info),
  ];

  Future<ExternalProvider?> getExternalProvider(String name) async {
    final info = await provider(name);
    return info == null ? null : providerOf(info);
  }

  Future<RuleSetInfo> inspectRules(String name, {String? url}) async {
    final info = await inspectRuleSet(name, url: url);
    return (
      behavior: RuleProviderBehavior.values.byName(info.behavior),
      format: RuleProviderFormat.values.byName(info.format),
    );
  }

  Future<String> dumpRules(String profilePath) async =>
      (await dumpRuleSet(profilePath)).text ?? '';

  Future<OutboundIpResult> probeOutboundIp(
    OutboundIpParams params, {
    Duration? guard,
  }) async => outboundIpResultOf(
    await outboundIp(
      params.proxyName,
      params.urls,
      reuse: params.reuse,
      timeout: params.timeout,
      guard: guard,
    ),
  );

  Future<List<ServiceCheckItem>> probeServices(
    ServiceCheckParams params, {
    Duration? guard,
  }) async => [
    for (final item in await checkServices(
      params.proxyName,
      params.names,
      timeout: params.timeout,
      guard: guard,
    ))
      serviceCheckItemOf(item),
  ];

  static MitmCheck mitmCheckOf(Map<String, Object?> result) {
    Map<MitmList, Map<int, T>> byLine<T>(
      Object? lists,
      T? Function(Map item) valueOf,
    ) => {
      if (lists is Map)
        for (final list in MitmList.values)
          if (lists[list.key] case final List items)
            list: {
              for (final item in items)
                if (item case {'index': final num index})
                  index.toInt(): ?valueOf(item),
            },
    };
    return (
      issues: byLine(
        result['issues'],
        (item) => switch (item['message']) {
          final String message => message,
          _ => null,
        },
      ),
      views: byLine(result['views'], (item) => _lineView(item['view'])),
    );
  }

  /// Null for a kind of line this build does not know.
  static MitmLineView? _lineView(Object? json) {
    if (json is! Map) {
      return null;
    }
    try {
      return MitmLineView.fromJson(Map<String, Object?>.from(json));
    } on Object {
      return null;
    }
  }

  Future<MitmExchangeList> getMitmExchanges(int connectionId) async =>
      MitmExchangeList.fromJson(
        Map<String, Object?>.from(await mitmExchanges(connectionId) as Map),
      );
}
