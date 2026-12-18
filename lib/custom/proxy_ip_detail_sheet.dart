import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/custom/proxy_ip_probe.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/ip_quality/labels.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _ipPureSourceLabel = 'IPPure';

Future<void> showIpPureDetailSheet(
  BuildContext context, {
  required String nodeName,
}) {
  return showNestedSheet<void>(
    context,
    builder: (_) => _IpPureDetailSheet(nodeName: nodeName),
  );
}

class _IpPureDetailSheet extends ConsumerWidget {
  const _IpPureDetailSheet({required this.nodeName});

  final String nodeName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final localizations = context.appLocalizations;
    final entry = ref.watch(
      proxyIpProbeProvider.select((state) => state[nodeName]),
    );
    final isLoading = entry?.phase == ProxyIpProbePhase.probing;
    final info = entry?.info;
    final hideIp = ref.watch(
      appSettingProvider.select((state) => state.hideIp),
    );
    final locationRows = _buildLocationRows(context, info);

    return Scaffold(
      title: localizations.outboundIp,
      actions: [
        AppBarActionButton(
          data: IconButtonData(
            glyph: AppGlyphs.refresh,
            tooltip: localizations.ipQualityRetry,
            isLoading: isLoading,
            onPressed: () =>
                ref.read(proxyIpProbeProvider.notifier).enqueue(nodeName),
          ),
        ),
      ],
      body: ListTextScope(
        scale: ListTextScale.compact,
        child: ListView(
          shrinkWrap: true,
          padding: context.listInsets.page().copyWith(
            bottom: 20 + context.bottomInset,
            top: context.contentTopPadding,
          ),
          children: [
            _buildBasicSection(context, info, hideIp: hideIp),
            if (locationRows.isNotEmpty)
              generateSection(
                title: localizations.ipLocation,
                items: locationRows,
              ),
            _buildNetworkSection(context, info),
          ],
        ),
      ),
    );
  }

  Widget _buildBasicSection(
    BuildContext context,
    IpPureInfo? info, {
    required bool hideIp,
  }) {
    final localizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final level = info?.qualityLevel;
    final scoreColor = switch (level) {
      IpQualityLevel.good => colorScheme.success,
      IpQualityLevel.normal => null,
      IpQualityLevel.risky when info?.isExtremeRisk ?? false =>
        colorScheme.error,
      IpQualityLevel.risky => colorScheme.warning,
      null => null,
    };
    final scoreText = switch ((info?.fraudScore, level)) {
      (final int score, final IpQualityLevel level) =>
        '$score / 100 (${level.label(context)})',
      (null, final IpQualityLevel level) => level.label(context),
      _ => '—',
    };
    final typeText = info == null
        ? '—'
        : (info.ipType?.label(context) ?? localizations.ipTypeUnknown);
    final originText = switch (info?.isBroadcast) {
      true => localizations.ipBroadcast,
      false => localizations.ipNative,
      null => null,
    };

    return generateSection(
      title: localizations.basicInfo,
      items: [
        DetailRow(
          title: localizations.ipAddress,
          copyText: info?.ip,
          value: Text(info == null ? '—' : (hideIp ? proxyIpMask : info.ip)),
        ),
        DetailRow(
          title: localizations.ipFraudScore,
          value: Text(scoreText, style: TextStyle(color: scoreColor)),
        ),
        DetailRow(title: localizations.ipType, value: Text(typeText)),
        if (originText != null)
          DetailRow(title: localizations.ipOrigin, value: Text(originText)),
      ],
    );
  }

  List<Widget> _buildLocationRows(BuildContext context, IpPureInfo? info) {
    final localizations = context.appLocalizations;
    final countryText = info?.countryLabel;
    final regionText = info?.regionLabel;
    final cityText = info?.city;
    final postalCodeText = info?.postalCode;
    final timezoneText = info?.timezone;
    final coordinatesText = info?.coordinatesLabel;

    return [
      if (countryText != null)
        DetailRow(title: localizations.ipCountry, value: Text(countryText)),
      if (regionText != null)
        DetailRow(title: localizations.ipRegion, value: Text(regionText)),
      if (cityText != null)
        DetailRow(title: localizations.ipCity, value: Text(cityText)),
      if (postalCodeText != null)
        DetailRow(
          title: localizations.ipPostalCode,
          value: Text(postalCodeText),
        ),
      if (timezoneText != null)
        DetailRow(title: localizations.ipTimezone, value: Text(timezoneText)),
      if (coordinatesText != null)
        DetailRow(
          title: localizations.ipCoordinates,
          copyText: coordinatesText,
          value: Text(coordinatesText),
        ),
    ];
  }

  Widget _buildNetworkSection(BuildContext context, IpPureInfo? info) {
    final localizations = context.appLocalizations;
    final asnText = info?.asn != null ? 'AS${info!.asn}' : null;

    return generateSection(
      title: localizations.network,
      items: [
        DetailRow(
          title: localizations.ipOrganization,
          copyText: info?.asOrganization,
          value: Text(info?.asOrganization ?? '—'),
        ),
        DetailRow(
          title: localizations.ipAsn,
          copyText: asnText,
          value: Text(asnText ?? '—'),
        ),
        DetailRow(
          title: localizations.ipQualitySources,
          value: const Text(_ipPureSourceLabel),
        ),
      ],
    );
  }
}
