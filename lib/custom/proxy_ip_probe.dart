import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/ip_quality/labels.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const proxyIpInfoRowHeight = 20.0;
const _proxyIpInfoLineGap = 4.0;
const _proxyIpInfoBlockHeight = proxyIpInfoRowHeight * 2 + _proxyIpInfoLineGap;
const proxyIpInfoRowGap = 6.0;
const proxyIpInfoExtraHeight = _proxyIpInfoBlockHeight + proxyIpInfoRowGap;

const ipPureInfoUrl = 'https://my.ippure.com/v1/info';
const _ipPureSourceLabel = 'IPPure';
const _ipMask = '*****';
const _skippedOutbounds = {'REJECT', 'REJECT-DROP', 'PASS'};

enum ProxyIpProbePhase { probing, ready, failed }

class IpPureInfo {
  const IpPureInfo({
    required this.ip,
    required this.countryCode,
    this.country,
    this.region,
    this.regionCode,
    this.city,
    this.timezone,
    this.longitude,
    this.latitude,
    this.postalCode,
    this.asn,
    this.asOrganization,
    this.isResidential,
    this.isBroadcast,
    this.fraudScore,
  });

  final String ip;
  final String countryCode;
  final String? country;
  final String? region;
  final String? regionCode;
  final String? city;
  final String? timezone;
  final String? longitude;
  final String? latitude;
  final String? postalCode;
  final int? asn;
  final String? asOrganization;
  final bool? isResidential;
  final bool? isBroadcast;
  final int? fraudScore;

  IpType? get ipType => switch (isResidential) {
    true => IpType.residential,
    false => IpType.hosting,
    null => null,
  };

  IpQualityLevel get qualityLevel {
    final score = fraudScore;
    if (score != null) {
      if (score >= 70) {
        return IpQualityLevel.risky;
      }
      if (score >= 40) {
        return IpQualityLevel.normal;
      }
      return IpQualityLevel.good;
    }
    if (isResidential == true && isBroadcast != true) {
      return IpQualityLevel.good;
    }
    if (isResidential == false && isBroadcast == true) {
      return IpQualityLevel.risky;
    }
    return IpQualityLevel.normal;
  }

  bool get isExtremeRisk => fraudScore != null && fraudScore! >= 80;

  String get compactRegionLabel {
    final cc = countryCode.trim().toUpperCase();
    final rc = regionCode?.trim().toUpperCase() ?? '';
    if (cc.isEmpty) {
      return rc;
    }
    if (rc.isEmpty || rc == cc) {
      return cc;
    }
    return '$cc·$rc';
  }

  String? get countryLabel => _formatNameWithCode(country, countryCode);

  String? get regionLabel => _formatNameWithCode(region, regionCode);

  String? get coordinatesLabel {
    final lat = latitude?.trim();
    final lng = longitude?.trim();
    if (lat == null || lat.isEmpty || lng == null || lng.isEmpty) {
      return null;
    }
    return '$lat, $lng';
  }

  static IpPureInfo? tryParseJson(String body) {
    if (body.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      final ip = _readString(decoded['ip']);
      if (ip == null) {
        return null;
      }
      return IpPureInfo(
        ip: ip,
        countryCode: (_readString(decoded['countryCode']) ?? '').toUpperCase(),
        country: _readString(decoded['country']),
        region: _readString(decoded['region']),
        regionCode: _readString(decoded['regionCode'])?.toUpperCase(),
        city: _readString(decoded['city']),
        timezone: _readString(decoded['timezone']),
        longitude: _readCoordinate(decoded['longitude']),
        latitude: _readCoordinate(decoded['latitude']),
        postalCode: _readString(decoded['postalCode']),
        asn: _readInt(decoded['asn']),
        asOrganization: _readString(decoded['asOrganization']),
        isResidential: _readBool(decoded['isResidential']),
        isBroadcast: _readBool(decoded['isBroadcast']),
        fraudScore: _readInt(decoded['fraudScore']),
      );
    } on FormatException {
      return null;
    }
  }

  @override
  bool operator ==(Object other) {
    return other is IpPureInfo &&
        other.ip == ip &&
        other.countryCode == countryCode &&
        other.country == country &&
        other.region == region &&
        other.regionCode == regionCode &&
        other.city == city &&
        other.timezone == timezone &&
        other.longitude == longitude &&
        other.latitude == latitude &&
        other.postalCode == postalCode &&
        other.asn == asn &&
        other.asOrganization == asOrganization &&
        other.isResidential == isResidential &&
        other.isBroadcast == isBroadcast &&
        other.fraudScore == fraudScore;
  }

  @override
  int get hashCode => Object.hash(
    ip,
    countryCode,
    country,
    region,
    regionCode,
    city,
    timezone,
    longitude,
    latitude,
    postalCode,
    asn,
    asOrganization,
    isResidential,
    isBroadcast,
    fraudScore,
  );
}

String? _formatNameWithCode(String? name, String? code) {
  final trimmedName = name?.trim() ?? '';
  final trimmedCode = code?.trim().toUpperCase() ?? '';
  if (trimmedName.isEmpty && trimmedCode.isEmpty) {
    return null;
  }
  if (trimmedName.isEmpty) {
    return trimmedCode;
  }
  if (trimmedCode.isEmpty || trimmedName.toUpperCase() == trimmedCode) {
    return trimmedName;
  }
  return '$trimmedName ($trimmedCode)';
}

String? _readString(Object? value) {
  if (value is! String) {
    return null;
  }
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String? _readCoordinate(Object? value) {
  return switch (value) {
    final String text => _readString(text),
    final num number => number.toString(),
    _ => null,
  };
}

int? _readInt(Object? value) {
  return switch (value) {
    final int number => number,
    final num number => number.round(),
    final String text => int.tryParse(text.trim()),
    _ => null,
  };
}

bool? _readBool(Object? value) {
  return value is bool ? value : null;
}

class ProxyIpProbeEntry {
  const ProxyIpProbeEntry({required this.phase, this.info});

  final ProxyIpProbePhase phase;
  final IpPureInfo? info;

  ProxyIpProbeEntry copyWith({ProxyIpProbePhase? phase, IpPureInfo? info}) {
    return ProxyIpProbeEntry(
      phase: phase ?? this.phase,
      info: info ?? this.info,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ProxyIpProbeEntry &&
        other.phase == phase &&
        other.info == info;
  }

  @override
  int get hashCode => Object.hash(phase, info);
}

class ProxyIpProbeNotifier extends Notifier<Map<String, ProxyIpProbeEntry>> {
  final TaskPool _probePool = TaskPool(3);
  final Set<String> _inFlight = {};
  int _generation = 0;

  @override
  Map<String, ProxyIpProbeEntry> build() {
    ref.listen(coreStatusProvider, (_, next) {
      if (next != CoreStatus.connected) {
        cancelPending();
      }
    });
    return const {};
  }

  void cancelPending() {
    _generation++;
    _inFlight.clear();
    if (state.isEmpty) {
      return;
    }
    var changed = false;
    final next = <String, ProxyIpProbeEntry>{};
    for (final entry in state.entries) {
      if (entry.value.phase == ProxyIpProbePhase.probing) {
        changed = true;
        if (entry.value.info != null) {
          next[entry.key] = entry.value.copyWith(
            phase: ProxyIpProbePhase.ready,
          );
        }
      } else {
        next[entry.key] = entry.value;
      }
    }
    if (changed) {
      state = next;
    }
  }

  void enqueue(String proxyName) {
    if (proxyName.isEmpty || _skippedOutbounds.contains(proxyName)) {
      return;
    }
    if (!_inFlight.add(proxyName)) {
      return;
    }
    final previous = state[proxyName];
    state = {
      ...state,
      proxyName: ProxyIpProbeEntry(
        phase: ProxyIpProbePhase.probing,
        info: previous?.info,
      ),
    };
    final generation = _generation;
    unawaited(_probePool.run(() => _probeIpPure(proxyName, generation)));
  }

  Future<void> _probeIpPure(String proxyName, int generation) async {
    try {
      if (generation != _generation || !ref.mounted) {
        return;
      }
      final result = await ref
          .read(coreHandlerProvider)
          .outboundIp(
            OutboundIpParams(
              proxyName: proxyName,
              urls: const [ipPureInfoUrl],
              timeout: outboundIpTimeoutDuration.inMilliseconds,
            ),
          );
      if (generation != _generation || !ref.mounted) {
        return;
      }
      final info = result.error == null
          ? IpPureInfo.tryParseJson(result.body)
          : null;
      if (info == null) {
        final previous = state[proxyName];
        state = {
          ...state,
          proxyName: ProxyIpProbeEntry(
            phase: ProxyIpProbePhase.failed,
            info: previous?.info,
          ),
        };
        return;
      }
      state = {
        ...state,
        proxyName: ProxyIpProbeEntry(
          phase: ProxyIpProbePhase.ready,
          info: info,
        ),
      };
    } catch (error) {
      commonPrint.log(
        'IPPure probe failed for $proxyName: $error',
        logLevel: LogLevel.warning,
      );
      if (generation != _generation || !ref.mounted) {
        return;
      }
      final previous = state[proxyName];
      state = {
        ...state,
        proxyName: ProxyIpProbeEntry(
          phase: ProxyIpProbePhase.failed,
          info: previous?.info,
        ),
      };
    } finally {
      _inFlight.remove(proxyName);
    }
  }
}

final proxyIpProbeProvider =
    NotifierProvider<ProxyIpProbeNotifier, Map<String, ProxyIpProbeEntry>>(
      ProxyIpProbeNotifier.new,
    );

class ProxyIpQualityRow extends ConsumerWidget {
  const ProxyIpQualityRow({super.key, required this.proxy});

  final Proxy proxy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isGroup = GroupType.values.any((type) => type.name == proxy.type);
    final nodeName = isGroup
        ? ref.watch(
            realSelectedProxyStateProvider(
              proxy.name,
            ).select((state) => state.proxyName),
          )
        : proxy.name;
    final entry = nodeName.isEmpty
        ? null
        : ref.watch(proxyIpProbeProvider.select((state) => state[nodeName]));

    return SizedBox(
      width: double.infinity,
      height: _proxyIpInfoBlockHeight,
      child: entry == null
          ? const SizedBox.shrink()
          : _ProxyIpQualityContent(nodeName: nodeName, entry: entry),
    );
  }
}

class _ProxyIpQualityContent extends ConsumerWidget {
  const _ProxyIpQualityContent({required this.nodeName, required this.entry});

  final String nodeName;
  final ProxyIpProbeEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = entry.info;
    final colorScheme = context.colorScheme;
    final localizations = context.appLocalizations;
    if (info == null) {
      if (entry.phase == ProxyIpProbePhase.probing) {
        return const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: _proxyIpInfoLineGap,
          children: [
            SizedBox(
              height: proxyIpInfoRowHeight,
              child: _ClippedRow(
                children: [
                  SkeletonPill(width: 38, height: 18),
                  SkeletonPill(width: 54, height: 18),
                ],
              ),
            ),
            SizedBox(
              height: proxyIpInfoRowHeight,
              child: _IpAndQualityRow(
                leading: SkeletonPill(width: 84, height: 14),
                trailing: SkeletonPill(width: 58, height: 18),
              ),
            ),
          ],
        );
      }
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(proxyIpProbeProvider.notifier).enqueue(nodeName),
        child: Align(
          alignment: AlignmentDirectional.topStart,
          child: SizedBox(
            height: proxyIpInfoRowHeight,
            child: _ClippedRow(
              children: [
                _CompactTag(
                  label: localizations.serviceFailed,
                  background: colorScheme.errorContainer,
                  foreground: colorScheme.onErrorContainer,
                ),
              ],
            ),
          ),
        ),
      );
    }

    final hideIp = ref.watch(
      appSettingProvider.select((state) => state.hideIp),
    );
    final shownIp = hideIp ? _ipMask : info.ip;
    final baseIpStyle = AppTextStyle.caption2
        .of(context)
        .copyWith(color: colorScheme.onSurfaceVariant);
    final ipStyle = hideIp ? baseIpStyle.toJetBrainsMono : baseIpStyle;

    final regionTag = info.compactRegionLabel;
    final typePart = info.ipType?.label(context) ?? localizations.ipTypeUnknown;
    final originPart = switch (info.isBroadcast) {
      true => localizations.ipBroadcast,
      false => localizations.ipNative,
      null => null,
    };
    final attributeTag = originPart == null
        ? typePart
        : '$typePart·$originPart';

    final level = info.qualityLevel;
    final scoreSuffix = info.fraudScore != null ? ' ${info.fraudScore}' : '';
    final qualityTag =
        '${localizations.ipQualityShort} ${level.label(context)}$scoreSuffix';

    final (qualityBg, qualityFg) = switch (level) {
      IpQualityLevel.good => (
        colorScheme.successContainer,
        colorScheme.onSuccessContainer,
      ),
      IpQualityLevel.normal => (
        colorScheme.surfaceContainerHighest,
        colorScheme.onSurfaceVariant,
      ),
      IpQualityLevel.risky when info.isExtremeRisk => (
        colorScheme.errorContainer,
        colorScheme.onErrorContainer,
      ),
      IpQualityLevel.risky => (
        colorScheme.warningContainer,
        colorScheme.onWarningContainer,
      ),
    };

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showIpPureDetailSheet(context, nodeName: nodeName),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: _proxyIpInfoLineGap,
        children: [
          SizedBox(
            height: proxyIpInfoRowHeight,
            child: _ClippedRow(
              children: [
                if (regionTag.isNotEmpty)
                  _CompactTag(
                    label: regionTag,
                    background: colorScheme.secondaryContainer,
                    foreground: colorScheme.onSecondaryContainer,
                  ),
                _CompactTag(
                  label: attributeTag,
                  background: colorScheme.surfaceContainerHighest,
                  foreground: colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
          SizedBox(
            height: proxyIpInfoRowHeight,
            child: _IpAndQualityRow(
              leading: Text(
                shownIp,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ipStyle,
              ),
              trailing: _CompactTag(
                label: qualityTag,
                background: qualityBg,
                foreground: qualityFg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _showIpPureDetailSheet(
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
    final colorScheme = context.colorScheme;
    final entry = ref.watch(
      proxyIpProbeProvider.select((state) => state[nodeName]),
    );
    final isLoading = entry?.phase == ProxyIpProbePhase.probing;
    final info = entry?.info;
    final hideIp = ref.watch(
      appSettingProvider.select((state) => state.hideIp),
    );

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

    final countryText = info?.countryLabel;
    final regionText = info?.regionLabel;
    final cityText = info?.city;
    final postalCodeText = info?.postalCode;
    final timezoneText = info?.timezone;
    final coordinatesText = info?.coordinatesLabel;
    final locationRows = <Widget>[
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

    final asnText = info?.asn != null ? 'AS${info!.asn}' : null;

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
            generateSection(
              title: localizations.basicInfo,
              items: [
                DetailRow(
                  title: localizations.ipAddress,
                  copyText: info?.ip,
                  value: Text(
                    info == null ? '—' : (hideIp ? _ipMask : info.ip),
                  ),
                ),
                DetailRow(
                  title: localizations.ipFraudScore,
                  value: Text(scoreText, style: TextStyle(color: scoreColor)),
                ),
                DetailRow(title: localizations.ipType, value: Text(typeText)),
                if (originText != null)
                  DetailRow(
                    title: localizations.ipOrigin,
                    value: Text(originText),
                  ),
              ],
            ),
            if (locationRows.isNotEmpty)
              generateSection(
                title: localizations.ipLocation,
                items: locationRows,
              ),
            generateSection(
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
                  title: localizations.ipQualitySource,
                  value: const Text(_ipPureSourceLabel),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ClippedRow extends StatelessWidget {
  const _ClippedRow({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          spacing: 4,
          children: children,
        ),
      ),
    );
  }
}

enum _IpQualityRowSlot { leading, trailing }

class _IpAndQualityRow extends StatelessWidget {
  const _IpAndQualityRow({required this.leading, required this.trailing});

  final Widget leading;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    return CustomMultiChildLayout(
      delegate: _IpAndQualityRowDelegate(
        textDirection: Directionality.of(context),
        spacing: 6,
      ),
      children: [
        LayoutId(id: _IpQualityRowSlot.leading, child: leading),
        LayoutId(id: _IpQualityRowSlot.trailing, child: trailing),
      ],
    );
  }
}

class _IpAndQualityRowDelegate extends MultiChildLayoutDelegate {
  _IpAndQualityRowDelegate({
    required this.textDirection,
    required this.spacing,
  });

  final TextDirection textDirection;
  final double spacing;

  @override
  void performLayout(Size size) {
    final trailingSize = layoutChild(
      _IpQualityRowSlot.trailing,
      BoxConstraints.loose(size),
    );
    final leadingMaxWidth = math.max(
      0.0,
      size.width - trailingSize.width - spacing,
    );
    final leadingSize = layoutChild(
      _IpQualityRowSlot.leading,
      BoxConstraints(maxWidth: leadingMaxWidth, maxHeight: size.height),
    );
    final leadingY = (size.height - leadingSize.height) / 2;
    final trailingY = (size.height - trailingSize.height) / 2;
    if (textDirection == TextDirection.rtl) {
      positionChild(
        _IpQualityRowSlot.leading,
        Offset(size.width - leadingSize.width, leadingY),
      );
      positionChild(_IpQualityRowSlot.trailing, Offset(0, trailingY));
    } else {
      positionChild(_IpQualityRowSlot.leading, Offset(0, leadingY));
      positionChild(
        _IpQualityRowSlot.trailing,
        Offset(size.width - trailingSize.width, trailingY),
      );
    }
  }

  @override
  bool shouldRelayout(_IpAndQualityRowDelegate oldDelegate) {
    return oldDelegate.textDirection != textDirection ||
        oldDelegate.spacing != spacing;
  }
}

class _CompactTag extends StatelessWidget {
  const _CompactTag({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 18,
      child: DecoratedBox(
        decoration: ShapeDecoration(color: background, shape: AppShape.full),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption2
                  .of(context, emphasized: true)
                  .copyWith(color: foreground, height: 1.0),
            ),
          ),
        ),
      ),
    );
  }
}
